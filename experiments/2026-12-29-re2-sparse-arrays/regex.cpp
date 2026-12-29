// Run one statement, by default one that compiles a regular expression,
// in an in-memory database. No R involved.
#include "duckdb.hpp"

#include <cstdio>

int main(int argc, char **argv) {
	const char *sql = argc > 1 ? argv[1] : "SELECT regexp_matches('abc', '[a-z]+') AS m";
	duckdb::DuckDB db(nullptr);
	duckdb::Connection con(db);
	std::printf("engine %s %s\n", duckdb::DuckDB::LibraryVersion(), duckdb::DuckDB::SourceID());
	std::fflush(stdout);
	auto res = con.Query(sql);
	if (res->HasError()) {
		std::printf("%s\n", res->GetError().c_str());
		return 2;
	}
	std::printf("%s", res->ToString().c_str());
	return 0;
}
