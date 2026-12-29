// The bundled RE2 on its own: no engine, no SQL, no R.
#include "re2/re2.h"

#include <cstdio>

int main() {
	bool m = duckdb_re2::RE2::PartialMatch("abc", "[a-z]+");
	std::printf("%s\n", m ? "true" : "false");
	return m ? 0 : 2;
}
