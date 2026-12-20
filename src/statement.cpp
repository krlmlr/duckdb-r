#include "duckdb/common/types/timestamp.hpp"
#include "duckdb/parser/parser.hpp"
#include "duckdb/parser/statement/relation_statement.hpp"
#include "duckdb/planner/statement_preprocessor.hpp"
#include "httplib.hpp"
#include "rapi.hpp"

#include <atomic>
#include <cmath>
#include <mutex>
#include "signal.hpp"
#include "typesr.hpp"

#include <R_ext/Utils.h>

// Handbook: handbook/usage/memory/reading/README.md
// (where a result's copies live per fetch path, and when each is freed)

// Avoid clash with TRUE and FALSE macros in older rtools
#undef TRUE
#undef FALSE

using namespace duckdb;
using namespace cpp11::literals;

namespace {

// Depth rather than a flag: a callback may run R code that starts another query
// over another registered table, and only the outermost return is safe.
// Atomic: written on R's thread, and read by whichever thread releases a reader.
std::atomic<idx_t> callback_depth {0};
// Never destroyed: what is still parked when R exits is left to the process,
// rather than destroyed by static destructors, which may run after the engine's own.
vector<duckdb::unique_ptr<RCallbackScope::ParkedBase>> &deferred_objects =
    *new vector<duckdb::unique_ptr<RCallbackScope::ParkedBase>>();
// Parking happens from whichever thread releases a reader, so the list is locked.
std::mutex deferred_lock;

} // namespace

namespace duckdb {

RCallbackScope::RCallbackScope() {
	callback_depth++;
}

RCallbackScope::~RCallbackScope() {
	callback_depth--;
}

bool RCallbackScope::Active() {
	return callback_depth > 0;
}

void RCallbackScope::Park(duckdb::unique_ptr<ParkedBase> object) {
	std::lock_guard<std::mutex> guard(deferred_lock);
	deferred_objects.push_back(std::move(object));
}

// Deliberately not called from the scope's own destructor: that returns into the
// duckdb call that made the callback, which still holds the lock. Draining has
// to wait for an entry point, where R is the caller and nothing is held.
void RCallbackScope::Drain() {
	if (Active()) {
		return;
	}
	// Swap first: destroying a statement runs duckdb code, which may register
	// another callback, and appending to a vector we are iterating would be UB.
	vector<duckdb::unique_ptr<ParkedBase>> to_destroy;
	{
		std::lock_guard<std::mutex> guard(deferred_lock);
		to_destroy.swap(deferred_objects);
	}
	for (auto &object : to_destroy) {
		object.reset();
	}
}

// Only a finalizer gets here with the statement still held, from a garbage collection or from R's exit,
// and a finalizer cannot know whether the client context lock is held where it runs.
// The statement is parked instead, so a finalizer never takes that lock.
RStatement::~RStatement() {
	if (stmt) {
		RCallbackScope::Defer(std::move(stmt));
	}
}

// A query result not run to its end ends its query on destruction, which takes the client context lock.
// Parked in this order, the stream and the result go before the context they read.
RQueryResult::~RQueryResult() {
	Untrack();
	if (RCallbackScope::Active()) {
		if (stream_wrapper) {
			RCallbackScope::Defer(std::move(stream_wrapper));
		}
		if (stream_result) {
			RCallbackScope::Defer(std::move(stream_result));
		}
		if (result) {
			RCallbackScope::Defer(std::move(result));
		}
		if (context) {
			RCallbackScope::Defer(std::move(context));
		}
	}
}

void RQueryResult::EndForAnotherStatement() {
	if (result) {
		invalidated = true;
		result->Close();
	}
	// A stream read to its end no longer holds the connection, and keeps reading as ended
	if (stream_result && stream_result->IsOpen()) {
		invalidated = true;
		stream_result->Close();
	}
}

duckdb::unique_ptr<DataChunk> RQueryResult::FetchChunk() {
	if (streamed && result) {
		stream_result = make_uniq<QueryResultStream<>>(std::move(result));
	}
	if (stream_result) {
		// A stream that failed reports its error when polled
		if (stream_result->Poll() == QueryResultState::EXECUTION_ERROR) {
			stream_result->GetErrorObject().Throw();
		}
		if (!stream_result->IsOpen()) {
			return nullptr;
		}
		auto chunk = stream_result->Fetch();
		if (!chunk && stream_result->HasError()) {
			stream_result->GetErrorObject().Throw();
		}
		return chunk;
	}
	auto chunk = result->Fetch();
	if (result->HasError()) {
		result->GetErrorObject().Throw();
	}
	return chunk;
}

// Ending the query takes the client context lock, which a running callback may hold, as in the destructor.
void RQueryResult::Release() {
	Untrack();
	pending_chunk.reset();
	if (RCallbackScope::Active()) {
		if (stream_result) {
			RCallbackScope::Defer(std::move(stream_result));
		}
		if (result) {
			RCallbackScope::Defer(std::move(result));
		}
	}
	stream_result.reset();
	result.reset();
	stream_drained = true;
}

} // namespace duckdb

[[cpp11::register]] void rapi_release(duckdb::stmt_eptr_t stmt) {
	RCallbackScope::Drain();

	auto stmt_ptr = stmt.release();
	if (stmt_ptr) {
		// Released by R, which holds nothing unless a callback is running
		if (!RCallbackScope::Active()) {
			stmt_ptr->stmt.reset();
		}
		delete stmt_ptr;
	}
}

// Every entry point that takes a statement asks this first: the pointer may have been released by dbClearResult().
static void CheckStatement(const duckdb::stmt_eptr_t &stmt, const char *context) {
	if (!stmt || !stmt.get() || !stmt->stmt) {
		rapi_error_with_context(context, "Invalid statement");
	}
}

static cpp11::list construct_retlist(duckdb::unique_ptr<PreparedStatement> stmt, const string &query, idx_t n_param,
                                     SEXP registered_dfs = R_NilValue) {
	cpp11::writable::list retlist;
	retlist.reserve(8);
	retlist.push_back({"str"_nm = query});

	auto stmtholder = make_uniq<RStatement>(std::move(stmt));

	retlist.push_back({"type"_nm = StatementTypeToString(stmtholder->stmt->GetStatementType())});
	retlist.push_back({"names"_nm = cpp11::as_sexp(IdentifiersToStrings(stmtholder->stmt->GetNames()))});

	cpp11::writable::strings rtypes;
	rtypes.reserve(stmtholder->stmt->GetTypes().size());

	for (auto &stype : stmtholder->stmt->GetTypes()) {
		string rtype = RApiTypes::DetectLogicalType(stype, "rapi_prepare");
		rtypes.push_back(rtype);
	}

	retlist.push_back({"rtypes"_nm = rtypes});
	retlist.push_back({"n_param"_nm = n_param});
	retlist.push_back(
	    {"return_type"_nm = StatementReturnTypeToString(stmtholder->stmt->GetStatementProperties().return_type)});
	retlist.push_back({"registered_dfs"_nm = registered_dfs});
	retlist.push_back({"ref"_nm = stmt_eptr_t(stmtholder.release())});

	return retlist;
}

[[cpp11::register]] cpp11::list rapi_prepare(duckdb::conn_eptr_t conn, std::string query, cpp11::environment env) {
	RCallbackScope::Drain();

	if (!conn || !conn.get() || !conn->conn) {
		rapi_error_with_context("rapi_prepare", "Invalid connection");
	}
	EndOpenResults(*conn->conn->context);

	// Create ScopedInterruptHandler to prevent deadlock when called re-entrantly
	// during progress bar callbacks. This will throw "ScopedInterruptHandler already active"
	// if another query is already executing, providing fast failure instead of deadlock.
	ScopedInterruptHandler signal_handler(conn->conn->context);

	D_ASSERT(conn->db->env == R_NilValue);
	conn->db->env = (SEXP)env;
	conn->db->env_convert_opts = &conn->convert_opts;
	conn->db->registered_dfs = Rf_cons(R_NilValue, R_NilValue);
	duckdb_httplib::detail::scope_exit reset_db_env([&]() {
		conn->db->env = R_NilValue;
		conn->db->env_convert_opts = nullptr;
		conn->db->registered_dfs = R_NilValue;
	});

	vector<unique_ptr<SQLStatement>> statements;
	try {
		Parser parser(*conn->conn->context);
		parser.ParseQuery(query);
		statements = std::move(parser.statements);
	} catch (std::exception &ex) {
		ErrorData error(ex);
		error.AddErrorLocation(query);
		// Pass ErrorData directly to preserve rich error information
		rapi_error_with_context("rapi_prepare", error);
	}
	if (statements.empty()) {
		// no statements to execute
		rapi_error_with_context("rapi_prepare", "No statements to execute");
	}

	// When extensions are disallowed for this driver (an affected non-libstdc++
	// Linux build, or duckdb(allow_extensions = FALSE)), refuse the whole
	// extension workflow. DuckDB parses INSTALL, FORCE INSTALL and LOAD all as
	// StatementType::LOAD_STATEMENT, so this one check forbids installing as well
	// as loading: LOAD would dlopen() a prebuilt (libstdc++) extension and crash R
	// (duckdb/duckdb-r#1107), and there is no point installing an extension that
	// can never be loaded. The decision is made in R (resolve_allow_extensions())
	// and plumbed here via the DBWrapper external pointer. Every parsed statement
	// is checked -- not just the last one returned to the caller -- so a LOAD
	// anywhere in a multi-statement query is caught. The user-facing message is
	// centralized in R: throw with context "load_extension" and an empty message,
	// and rapi_error() fills in the text from extensions_disabled_error().
	if (!conn->db->allow_extensions) {
		for (auto &statement : statements) {
			if (statement->type == StatementType::LOAD_STATEMENT) {
				rapi_error_with_context("load_extension", "");
			}
		}
	}

	unique_ptr<SQLStatement> last_statement;
	for (idx_t i = 0; i < statements.size(); i++) {
		vector<unique_ptr<SQLStatement>> fragments;
		fragments.push_back(std::move(statements[i]));
		// A PRAGMA can expand to a LOAD (import_database runs the SQL it reads from disk). The engine expands it
		// while running it, so a copy is expanded here and checked as a whole before any of it runs.
		if (!conn->db->allow_extensions && fragments[0]->type == StatementType::PRAGMA_STATEMENT) {
			auto &context = *conn->conn->context;
			PreprocessedStatement expanded;
			try {
				context.RunFunctionInTransaction(
				    [&] { expanded = StatementPreprocessor(context).ExpandStatement(fragments[0]->Copy()); });
			} catch (std::exception &ex) {
				ErrorData error(ex);
				error.AddErrorLocation(query);
				rapi_error_with_context("rapi_prepare", error);
			}
			for (auto &fragment : expanded.statements) {
				if (fragment->type == StatementType::LOAD_STATEMENT) {
					rapi_error_with_context("load_extension", "");
				}
			}
		}
		for (idx_t j = 0; j < fragments.size(); j++) {
			auto &fragment = fragments[j];
			if (i + 1 == statements.size() && j + 1 == fragments.size()) {
				last_statement = std::move(fragment);
				break;
			}
			auto res = conn->conn->Query(std::move(fragment));
			if (res->HasError()) {
				// Mirrors ClientContext::Query(const string &), which rolls back the implicit transaction a PRAGMA's
				// expansion runs in when one of its statements fails. Query(unique_ptr<SQLStatement>) does so only
				// for an error raised before execution, and leaves the transaction open and aborted otherwise.
				// Ahead of HandleInterrupt(), so that an interrupted fragment is rolled back too.
				auto &transaction = conn->conn->context->transaction;
				if (transaction.HasActiveTransaction() && transaction.GetAutoRollback()) {
					transaction.Rollback(res->GetErrorObject());
				}
			}
			signal_handler.HandleInterrupt();
			if (res->HasError()) {
				// `GetErrorObject()`, not `GetError()`: the latter is the formatted
				// message, and rebuilding an `ErrorData` from it would report every
				// failure as INVALID with no extra info.
				rapi_error_with_context("rapi_prepare", res->GetErrorObject());
			}
		}
	}
	// The last statement is the call's result; a PRAGMA that expands to nothing is answered where it runs.
	auto stmt = conn->conn->Prepare(std::move(last_statement));

	signal_handler.HandleInterrupt();

	signal_handler.Disable();

	if (stmt->HasError()) {
		ErrorData error(stmt->GetErrorObject());
		rapi_error_with_context("rapi_prepare", error);
	}
	auto n_param = stmt->GetParameterCount();
	return construct_retlist(std::move(stmt), query, n_param, conn->db->registered_dfs);
}

static SEXP rapi_execute_impl(RStatement *stmt, const duckdb::ConvertOpts &convert_opts, bool allow_stream_result);

// The structural checks on the parameters, which `dbBind()` makes through `rapi_bind_check()`
// before it defers execution, and `rapi_bind()` makes again when it executes.
// Returns the number of rows to bind.
static R_len_t CheckBindParameters(const duckdb::stmt_eptr_t &stmt, const cpp11::list &params) {
	CheckStatement(stmt, "rapi_bind");

	auto n_param = stmt->stmt->GetParameterCount();

	if (n_param == 0) {
		rapi_error_with_context("rapi_bind", "`dbBind()` called but query takes no parameters");
	}

	if (params.size() != R_xlen_t(n_param)) {
		std::string error_msg = "Bind parameters need to be a list of length " + std::to_string(n_param);
		rapi_error_with_context("rapi_bind", error_msg);
	}

	// Refused before the rows are counted in the first parameter
	for (R_xlen_t param_idx = 0; param_idx < params.size(); param_idx++) {
		auto error =
		    RApiTypes::ArrayParameterError(params[param_idx], "params[[" + std::to_string(param_idx + 1) + "]]");
		if (!error.empty()) {
			rapi_error_with_context("rapi_bind", error);
		}
	}

	// A data frame binds as STRUCT, one value per row, so the rows are counted by type, not by length.
	R_len_t n_rows = RApiTypes::GetVecSize(params[0]);

	for (auto param = std::next(params.begin()); param != params.end(); ++param) {
		if (RApiTypes::GetVecSize(*param) != n_rows) {
			rapi_error_with_context("rapi_bind", "Bind parameter values need to have the same length");
		}
	}

	return n_rows;
}

[[cpp11::register]] void rapi_bind_check(duckdb::stmt_eptr_t stmt, cpp11::list params) {
	CheckBindParameters(stmt, params);
}

[[cpp11::register]] cpp11::list rapi_bind(duckdb::stmt_eptr_t stmt, cpp11::list params,
                                          duckdb::ConvertOpts convert_opts) {
	RCallbackScope::Drain();

	R_len_t n_rows = CheckBindParameters(stmt, params);
	auto n_param = stmt->stmt->GetParameterCount();

	stmt->parameters.clear();
	stmt->parameters.resize(n_param);

	bool arrow = convert_opts.arrow == ConvertOpts::ArrowConversion::ENABLED;
	bool allow_stream = convert_opts.allow_stream_result == ConvertOpts::AllowStreamResult::ENABLED;

	// The legacy arrow path (`dbSendQuery(arrow = TRUE)`) materializes results and
	// has never supported binding multiple rows; preserve that error.
	if (arrow && !allow_stream && n_rows != 1) {
		rapi_error_with_context("rapi_bind", "Bind parameter values need to have length one for arrow queries");
	}

	// Streaming results from the same prepared statement cannot coexist
	// (each execution ends the previous one's query). Materialize
	// per-row results when binding multiple rows. This applies to the arrow
	// path and the data-frame path (dbSendQuery(stream = TRUE)) alike.
	bool allow_stream_result = allow_stream && n_rows == 1;

	cpp11::writable::list out;
	out.reserve(n_rows);

	for (idx_t row_idx = 0; row_idx < (size_t)n_rows; ++row_idx) {
		for (idx_t param_idx = 0; param_idx < (idx_t)params.size(); param_idx++) {
			SEXP valsexp = params[(size_t)param_idx];
			auto val = RApiTypes::SexpToValue(valsexp, row_idx);
			stmt->parameters[param_idx] = val;
		}

		// Protection error is flagged by rchk
		cpp11::sexp res = rapi_execute_impl(stmt.get(), convert_opts, allow_stream_result);
		out.push_back(res);
	}

	return out;
}

// Create the result data frame and allocate columns, without any values yet.
// Note we cannot use cpp11's data frame here as it tries to calculate the number of rows itself,
// but gives the wrong answer if the first column is another data frame. So we set the necessary
// attributes manually.
static cpp11::writable::list duckdb_r_allocate_df(const vector<LogicalType> &types, const vector<Identifier> &names,
                                                  idx_t nrows, const duckdb::ConvertOpts &convert_opts,
                                                  const char *caller) {
	cpp11::writable::list data_frame;
	data_frame.reserve(types.size());

	for (size_t col_idx = 0; col_idx < types.size(); col_idx++) {
		cpp11::sexp varvalue =
		    duckdb_r_allocate(types[col_idx], nrows, names[col_idx].GetIdentifierName(), convert_opts, caller);
		duckdb_r_decorate(types[col_idx], varvalue, convert_opts);
		data_frame.push_back(varvalue);
	}

	return data_frame;
}

SEXP duckdb::duckdb_execute_R_impl(QueryResult *result, const duckdb::ConvertOpts &convert_opts, SEXP class_) {
	// step 2: create result data frame and allocate columns
	auto ncols = result->GetTypes().size();
	if (ncols == 0) {
		return Rf_ScalarReal(0); // no need for protection because no allocation can happen afterwards
	}

	auto nrows = result->RowCount();

	// Propagate the session's TimeZone so TIMESTAMP WITH TIME ZONE columns
	// can be tagged with the timezone DuckDB used to format their value.
	ConvertOpts local_convert_opts = convert_opts;
	local_convert_opts.session_time_zone = result->client_properties.time_zone;

	cpp11::writable::list data_frame = duckdb_r_allocate_df(result->GetTypes(), result->GetNames(), nrows,
	                                                        local_convert_opts, "duckdb_execute_R_impl");

	// step 3: set values from chunks
	idx_t dest_offset = 0;
	for (auto &chunk : result->Collection().Chunks()) {
		D_ASSERT(chunk.ColumnCount() == ncols);
		D_ASSERT(chunk.ColumnCount() == (idx_t)Rf_length(data_frame));
		for (size_t col_idx = 0; col_idx < chunk.ColumnCount(); col_idx++) {
			duckdb_r_transform(chunk.data[col_idx], data_frame[col_idx], dest_offset, chunk.size(), local_convert_opts,
			                   result->GetNames()[col_idx].GetIdentifierName());
		}
		dest_offset += chunk.size();
	}

	D_ASSERT(dest_offset == nrows);

	// Convert to SEXP, finalize length
	(void)(SEXP)data_frame;

	SET_NAMES(data_frame, StringsToSexp(IdentifiersToStrings(result->GetNames())));
	duckdb_r_df_decorate(data_frame, nrows, class_);

	// at this point data_frame is fully allocated and the only protected SEXP

	return data_frame;
}

// Refuse a result column R cannot hold before the statement runs,
// so that a statement with side effects, such as INSERT ... RETURNING, is not run for rows the conversion then refuses.
// duckdb_r_typeof() is the judge, and throws the message the conversion would,
// for a column or for anything nested in it (handbook/usage/types/README.md).
static void CheckResultTypeForR(const LogicalType &type, const string &name) {
	switch (type.id()) {
	case LogicalTypeId::UNKNOWN:
	case LogicalTypeId::SQLNULL:
		// Resolved when the parameters are bound, or holding no value to convert
		return;
	case LogicalTypeId::LIST:
		CheckResultTypeForR(ListType::GetChildType(type), name);
		return;
	case LogicalTypeId::ARRAY:
		CheckResultTypeForR(ArrayType::GetChildType(type), name);
		return;
	case LogicalTypeId::MAP:
		CheckResultTypeForR(MapType::KeyType(type), name);
		CheckResultTypeForR(MapType::ValueType(type), name);
		return;
	case LogicalTypeId::STRUCT:
	case LogicalTypeId::TUPLE:
		for (const auto &child : RApiTypes::StructLikeChildTypes(type)) {
			CheckResultTypeForR(child.second, name + "$" + child.first);
		}
		return;
	default:
		(void)duckdb_r_typeof(type, name, "rapi_execute");
		return;
	}
}

// Convert an already-collected set of chunks into a data.frame.
// The chunk-pull counterpart of duckdb_execute_R_impl(), used by rapi_stream_fetch().
static SEXP duckdb_r_chunks_to_df(const vector<duckdb::unique_ptr<DataChunk>> &chunks, const vector<LogicalType> &types,
                                  const vector<string> &names, const duckdb::ConvertOpts &convert_opts) {
	idx_t nrows = 0;
	for (auto &chunk : chunks) {
		nrows += chunk->size();
	}

	vector<Identifier> identifiers;
	identifiers.reserve(names.size());
	for (auto &name : names) {
		identifiers.emplace_back(name);
	}
	cpp11::writable::list data_frame =
	    duckdb_r_allocate_df(types, identifiers, nrows, convert_opts, "rapi_stream_fetch");

	idx_t dest_offset = 0;
	for (auto &chunk : chunks) {
		D_ASSERT(chunk->ColumnCount() == types.size());
		for (size_t col_idx = 0; col_idx < chunk->ColumnCount(); col_idx++) {
			duckdb_r_transform(chunk->data[col_idx], data_frame[col_idx], dest_offset, chunk->size(), convert_opts,
			                   names[col_idx]);
		}
		dest_offset += chunk->size();
	}

	D_ASSERT(dest_offset == nrows);

	// Convert to SEXP, finalize length
	(void)(SEXP)data_frame;

	SET_NAMES(data_frame, StringsToSexp(names));
	duckdb_r_df_decorate(data_frame, nrows, RStrings::get().dataframe_str);

	return data_frame;
}

static SEXP rapi_execute_impl(RStatement *stmt, const duckdb::ConvertOpts &convert_opts, bool allow_stream_result) {
	// Only the conversion to R vectors needs the check: an Arrow result carries every type.
	if (convert_opts.arrow != ConvertOpts::ArrowConversion::ENABLED) {
		const auto &types = stmt->stmt->GetTypes();
		const auto &names = stmt->stmt->GetNames();
		for (idx_t col_idx = 0; col_idx < types.size(); col_idx++) {
			CheckResultTypeForR(types[col_idx], names[col_idx].GetIdentifierName());
		}
	}

	auto context = stmt->stmt->TryGetContext();
	if (context) {
		EndOpenResults(*context);
	}
	ScopedInterruptHandler signal_handler(context);

	// A streamed result is submitted, and runs as it is read. Whether it streams is decided by the statement as
	// written, because a prepared execution reports the EXECUTE that runs it, as the engine's own ADBC driver does
	// (ExecuteArrow() in the vendored src/common/adbc/adbc.cpp).
	duckdb::unique_ptr<QueryResult> generic_result;
	bool streamed = false;
	if (allow_stream_result) {
		generic_result = stmt->stmt->Submit(stmt->parameters);
		if (!generic_result->HasError()) {
			// A reader that may stop early: a SELECT that writes is completed rather than streamed, since a stream
			// abandoned before its end is rolled back, with the transaction it runs in.
			streamed = StreamsByDefault(stmt->stmt->GetStatementType(), *generic_result,
			                            /* reads_to_the_end = */ false);
			if (!streamed) {
				generic_result->Complete();
			}
		}
	} else {
		generic_result = stmt->stmt->Execute(stmt->parameters);
	}

	signal_handler.HandleInterrupt();

	signal_handler.Disable();

	if (generic_result->HasError()) {
		// The error object rather than its message, so that the exception type
		// and extra info survive to the caller -- see rapi_prepare() above.
		rapi_error_with_context("rapi_execute", generic_result->GetErrorObject());
	}

	if (convert_opts.arrow == ConvertOpts::ArrowConversion::ENABLED || allow_stream_result) {
		// Both the Arrow path and the data-frame streaming path
		// (dbSendQuery(stream = TRUE)) hand the result to R as an externalptr.
		// The result streams when the statement streams by default, and was completed otherwise;
		// rapi_stream_fetch() works chunk-wise on either.
		auto query_result = make_uniq<RQueryResult>(std::move(context), std::move(generic_result), streamed);
		rqry_eptr_t query_resultsexp(query_result.release());
		return query_resultsexp;
	} else {
		auto result = generic_result.get();

		// A PRAGMA that expanded to nothing has no columns, and returns what any other PRAGMA returns:
		// no rows of one `Success` column, as before the engine expanded it while running it.
		if (result->ColumnCount() == 0 && stmt->stmt->GetStatementType() == StatementType::PRAGMA_STATEMENT) {
			vector<LogicalType> types {LogicalType::BOOLEAN};
			vector<Identifier> names {Identifier("Success")};
			cpp11::writable::list data_frame = duckdb_r_allocate_df(types, names, 0, convert_opts, "rapi_execute");
			SET_NAMES(data_frame, StringsToSexp({"Success"}));
			duckdb_r_df_decorate(data_frame, 0, RStrings::get().dataframe_str);
			return data_frame;
		}

		// Avoid rchk warning, it sees QueryResult::~QueryResult() as an allocating function
		cpp11::sexp out = duckdb_execute_R_impl(result, convert_opts, RStrings::get().dataframe_str);
		return out;
	}
}

[[cpp11::register]] SEXP rapi_execute(duckdb::stmt_eptr_t stmt, duckdb::ConvertOpts convert_opts) {
	RCallbackScope::Drain();

	CheckStatement(stmt, "rapi_execute");

	bool allow_stream_result = convert_opts.allow_stream_result == ConvertOpts::AllowStreamResult::ENABLED;
	return rapi_execute_impl(stmt.get(), convert_opts, allow_stream_result);
}

// Split `chunk` after `keep` rows: the tail moves into a fresh flat chunk that
// is returned, `chunk` itself is truncated to its first `keep` rows.
static duckdb::unique_ptr<DataChunk> duckdb_r_split_chunk_tail(DataChunk &chunk, idx_t keep) {
	D_ASSERT(keep < chunk.size());
	auto tail = make_uniq<DataChunk>();
	tail->Initialize(Allocator::DefaultAllocator(), chunk.GetTypes(), chunk.size() - keep);
	chunk.Copy(*tail, keep);
	chunk.SetChildCardinality(keep);
	return tail;
}

// Pull up to `n` rows (all remaining rows for n = -1) from a result created
// with streaming enabled, and convert them to a data.frame. Returns
// list(df = <data.frame>, eof = <logical>); `eof` is TRUE once the result is
// fully drained and no split-off tail remains buffered.
[[cpp11::register]] cpp11::list rapi_stream_fetch(duckdb::rqry_eptr_t qry_res, double n,
                                                  duckdb::ConvertOpts convert_opts) {
	RCallbackScope::Drain();

	CheckQueryResult(qry_res, "rapi_stream_fetch");
	auto &wrapper = *qry_res.get();
	if (!wrapper.result && !wrapper.stream_result) {
		rapi_error_with_context("rapi_stream_fetch", "Result has already been consumed");
	}
	// The engine reports an invalidated result as the end of the stream, which would read as a complete result.
	if (wrapper.Invalidated()) {
		rapi_error_with_context("rapi_stream_fetch", INVALIDATED_MESSAGE);
	}
	if (wrapper.fetch_interrupted) {
		rapi_error_with_context("rapi_stream_fetch",
		                        "A fetch from this query result was interrupted, and the rows it had read are lost. "
		                        "Run the query again.");
	}

	// -1 for all remaining rows, else a whole number of rows that converts to idx_t exactly
	if (!(n == -1 || (std::isfinite(n) && n >= 0 && n == std::floor(n) && n <= 9007199254740992.0))) {
		rapi_error_with_context("rapi_stream_fetch", "`n` must be -1 or a non-negative whole number");
	}
	bool unlimited = n < 0;
	idx_t target = unlimited ? 0 : (idx_t)n;

	vector<duckdb::unique_ptr<DataChunk>> chunks;
	idx_t total = 0;

	// From the first row taken off the result to the return of the converted rows, an interrupt would drop rows
	// the result has already moved past. The handler is installed for the whole span, on either kind of result,
	// when the call can take rows at all: for a streamed result, fetching continues query execution, which can
	// take arbitrarily long, and Ctrl-C aborts the query as in rapi_execute_impl(); for either, converting many
	// rows takes long too. Without rows to take, an interrupt loses nothing, and interrupting the context could
	// abort another result on the connection.
	// An interrupt it catches marks the result, so the next fetch fails rather than serving later rows, or none
	// with eof = TRUE, as though nothing had been lost. The handler is removed before its flag is read, once,
	// so no signal falls between the mark and the raise; the guard does the same on every way out, a conversion
	// that throws included. What it cannot catch is an interrupt after it is removed: between that read and
	// R binding the value this function returns. R raises that one once .Call() returns, and the R caller has to
	// mark the result itself (plan/PLAN-streaming-results.md).
	// A result not yet read to its end always reads, if only one chunk ahead (below).
	bool may_take = (wrapper.pending_chunk && (unlimited || target > 0)) || !wrapper.stream_drained;
	ScopedInterruptHandler signal_handler(may_take ? wrapper.context : nullptr);
	struct InterruptMark {
		ScopedInterruptHandler &handler;
		RQueryResult &result;
		// Whether the handler caught an interrupt, which is then recorded on the result
		bool Settle() {
			handler.Disable();
			if (handler.Interrupted()) {
				result.fetch_interrupted = true;
				return true;
			}
			return false;
		}
		~InterruptMark() {
			Settle();
		}
	} interrupt_mark {signal_handler, wrapper};

	// Serve the tail split off by the previous fetch first.
	if (wrapper.pending_chunk && (unlimited || total < target)) {
		auto pending = std::move(wrapper.pending_chunk);
		if (!unlimited && pending->size() > target - total) {
			wrapper.pending_chunk = duckdb_r_split_chunk_tail(*pending, target - total);
		}
		total += pending->size();
		chunks.push_back(std::move(pending));
	}

	// A fetch that has its rows reads one chunk ahead into the buffered tail, unless one is buffered already,
	// so that `eof` turns TRUE with the fetch that returns the last row, not only with the next, empty one,
	// and a result without rows reads as complete after `n = 0`. Rows read ahead are kept, not lost.
	if (!wrapper.stream_drained && (unlimited || total < target || !wrapper.pending_chunk)) {
		ErrorData error;
		bool fetch_hit_end = false;
		while (true) {
			duckdb::unique_ptr<DataChunk> chunk;
			try {
				chunk = wrapper.FetchChunk();
			} catch (std::exception &ex) {
				error = ErrorData(ex);
				break;
			}
			if (!chunk || chunk->size() == 0) {
				fetch_hit_end = true;
				break;
			}
			if (!unlimited && total >= target) {
				// The chunk read ahead
				wrapper.pending_chunk = std::move(chunk);
				break;
			}
			if (!unlimited && chunk->size() > target - total) {
				wrapper.pending_chunk = duckdb_r_split_chunk_tail(*chunk, target - total);
			}
			total += chunk->size();
			chunks.push_back(std::move(chunk));
			if (wrapper.pending_chunk) {
				break;
			}
		}
		if (fetch_hit_end) {
			wrapper.stream_drained = true;
		}

		if (error.HasError()) {
			if (interrupt_mark.Settle()) {
				signal_handler.HandleInterrupt();
			}
			rapi_error_with_context("rapi_stream_fetch", error);
		}
	}

	// Propagate the session's TimeZone so TIMESTAMP WITH TIME ZONE columns
	// are tagged the same way as on the materialized path
	// (see duckdb_execute_R_impl()).
	ConvertOpts local_convert_opts = convert_opts;
	local_convert_opts.session_time_zone = wrapper.client_properties.time_zone;

	cpp11::sexp df = duckdb_r_chunks_to_df(chunks, wrapper.types, wrapper.names, local_convert_opts);

	cpp11::writable::list out;
	out.reserve(2);
	out.push_back({"df"_nm = df});
	out.push_back({"eof"_nm = cpp11::as_sexp(wrapper.stream_drained && !wrapper.pending_chunk)});

	if (interrupt_mark.Settle()) {
		signal_handler.HandleInterrupt();
	}
	return out;
}

// Release a streaming result before its externalptr is garbage-collected:
// ends the underlying query (freeing the connection for the next query)
// and drops any buffered tail. Safe to call more than once.
[[cpp11::register]] void rapi_stream_close(duckdb::rqry_eptr_t qry_res) {
	RCallbackScope::Drain();

	CheckQueryResult(qry_res, "rapi_stream_close");
	qry_res->Release();
}
