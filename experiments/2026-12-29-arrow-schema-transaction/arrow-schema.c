/* Exports the Arrow schema of a finished query result through the public C API:
   an untyped GEOMETRY, one with a CRS, and the same one inside BEGIN.
   Handbook: /handbook/meta/experiments/README.md. run.sh builds and runs this. */

#include "duckdb.h"
#include <stdio.h>

/* The schema structure of the Arrow C data interface, which duckdb.h only declares. */
struct ArrowSchema {
	const char *format, *name, *metadata;
	int64_t flags, n_children;
	struct ArrowSchema **children, *dictionary;
	void (*release)(struct ArrowSchema *);
	void *private_data;
};

static void export_schema(duckdb_connection con, const char *sql) {
	duckdb_result res;
	if (duckdb_query(con, sql, &res) != DuckDBSuccess) {
		printf("%s\n  query failed: %s\n", sql, duckdb_result_error(&res));
		return;
	}
	duckdb_arrow_options options = duckdb_result_get_arrow_options(&res);
	duckdb_logical_type type = duckdb_column_logical_type(&res, 0);
	const char *name = "geom";
	struct ArrowSchema schema = {0};
	duckdb_error_data err = duckdb_to_arrow_schema(options, &type, &name, 1, &schema);
	printf("%s\n  %s\n", sql, err ? duckdb_error_data_message(err) : "ok");
	if (schema.release) {
		schema.release(&schema);
	}
	duckdb_destroy_error_data(&err);
	duckdb_destroy_logical_type(&type);
	duckdb_destroy_arrow_options(&options);
	duckdb_destroy_result(&res);
}

int main(void) {
	duckdb_database db;
	duckdb_connection con;
	if (duckdb_open(NULL, &db) != DuckDBSuccess || duckdb_connect(db, &con) != DuckDBSuccess) {
		return 1;
	}
	duckdb_result version;
	duckdb_query(con, "SELECT source_id FROM pragma_version()", &version);
	char *text = duckdb_value_varchar(&version, 0, 0);
	printf("%s\n", text);
	duckdb_free(text);
	duckdb_destroy_result(&version);

	export_schema(con, "SELECT 'POINT (1 2)'::GEOMETRY AS geom");
	export_schema(con, "SELECT 'POINT (1 2)'::GEOMETRY('OGC:CRS84') AS geom");
	duckdb_query(con, "BEGIN", NULL);
	export_schema(con, "SELECT 'POINT (1 2)'::GEOMETRY('OGC:CRS84') AS geom");
	duckdb_query(con, "COMMIT", NULL);

	duckdb_disconnect(&con);
	duckdb_close(&db);
	return 0;
}
