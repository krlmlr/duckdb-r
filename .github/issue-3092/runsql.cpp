// Runs the SQL read from standard input on libduckdb's C API: runsql [<database>] < file.sql
#include "duckdb.h"
#include <cstdio>
#include <iostream>
#include <iterator>
#include <string>

int main(int argc, char **argv) {
	std::string sql((std::istreambuf_iterator<char>(std::cin)), std::istreambuf_iterator<char>());
	duckdb_database db;
	duckdb_connection con;
	if (duckdb_open(argc > 1 ? argv[1] : nullptr, &db) != DuckDBSuccess || duckdb_connect(db, &con) != DuckDBSuccess) {
		return 2;
	}
	duckdb_extracted_statements statements;
	idx_t count = duckdb_extract_statements(con, sql.c_str(), &statements);
	int status = count ? 0 : 2;
	for (idx_t i = 0; i < count && !status; i++) {
		duckdb_prepared_statement prepared = nullptr;
		duckdb_result result = {};
		if (duckdb_prepare_extracted_statement(con, statements, i, &prepared) != DuckDBSuccess) {
			printf("%s\n", duckdb_prepare_error(prepared));
			status = 1;
		} else if (duckdb_execute_prepared(prepared, &result) != DuckDBSuccess) {
			printf("%s\n", duckdb_result_error(&result));
			status = 1;
		} else {
			for (idx_t row = 0; row < duckdb_row_count(&result); row++) {
				for (idx_t col = 0; col < duckdb_column_count(&result); col++) {
					char *value = duckdb_value_varchar(&result, col, row);
					printf("%s%s", col ? "," : "", value ? value : "NULL");
					duckdb_free(value);
				}
				printf("\n");
			}
		}
		duckdb_destroy_result(&result);
		duckdb_destroy_prepare(&prepared);
	}
	duckdb_destroy_extracted(&statements);
	duckdb_disconnect(&con);
	duckdb_close(&db);
	return status;
}
