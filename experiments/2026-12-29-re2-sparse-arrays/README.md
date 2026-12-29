# RE2's sparse arrays under valgrind, without R

*What it measures:* which builds of DuckDB let valgrind's memcheck report uninitialised reads
when a query compiles a regular expression ([#3098](https://github.com/duckdb/duckdb-r/issues/3098)):
upstream's command-line client, a C++ program built from the engine this package vendors, and the bundled RE2 alone,
the last two as they are, with `patch/0137`, and with `RE2_ON_VALGRIND` defined.

*When and on what:* 2026-12-29, Linux x86_64 with 4 cores, Ubuntu 24.04, g++ 13.3.0, valgrind 3.22.0, no R.
The engine is DuckDB v2.0.1, `duckdb/duckdb@8d78114e90`, as vendored at 88457b6e2c.
The clients are upstream's Linux amd64 binaries of three engines:
the v2.0.1 release, v2.0.2-alpha63108 (`1e6a258410`, that day's tip of `v2.0-cyanoptera`),
and v2.1.0-alpha63610 (`963fdefcd1`, the newest build of `main` upstream had published).

*What it supports:* what [`architecture/engine/`](/handbook/architecture/engine/README.md) says about the sparse arrays of the vendored RE2.

## Findings

**Upstream's client does not show it.**
On all three engines memcheck reports nothing for the statement:

```sh
valgrind --track-origins=yes --error-exitcode=1 \
  ./duckdb -no-init -csv -c "SELECT regexp_matches('abc', '[a-z]+') AS m"
```

Upstream's CMake build defines `RE2_ON_VALGRIND` for RE2, unconditionally, in `third_party/re2/CMakeLists.txt:45`.

**The vendored engine shows it without R.**
[`regex.cpp`](regex.cpp) runs the same statement in a program built from the package's source list, include paths and defines,
and memcheck exits with 1.
Upstream's `scripts/package_build.py`, which writes that list, does not carry the define, and `src/Makevars` does not set it.

**RE2 alone shows it too.**
[`re2_only.cpp`](re2_only.cpp) compiles `[a-z]+` without an engine.
Built without the define from upstream's `third_party/re2` at `8d78114e90`, `1e6a258410` and `7598e96c68` (`main` that day),
it gave 137 errors from 76 contexts each time.

**The patch and the define silence it equally**, in the program and in RE2 alone.
The expected output is 0 errors throughout, and [`run.txt`](run.txt) is what [`run.sh`](run.sh) printed:

```text
v2.0.1,8d78114e90
cli-v2.0.1: exit 0, 0 errors from 0 contexts
v2.0.2-alpha63108,1e6a258410
cli-v2.0-cyanoptera: exit 0, 0 errors from 0 contexts
v2.1.0-alpha63610,963fdefcd1
cli-main: exit 0, 0 errors from 0 contexts
engine: exit 1, 271 errors from 55 contexts
engine-patched: exit 0, 0 errors from 0 contexts
engine-define: exit 0, 0 errors from 0 contexts
re2: exit 1, 137 errors from 76 contexts
re2-patched: exit 0, 0 errors from 0 contexts
re2-define: exit 0, 0 errors from 0 contexts
```

The first report of `engine`, shortened to the frames in RE2 and the caller:

```text
engine v2.0.1 8d78114e90
Conditional jump or move depends on uninitialised value(s)
   at duckdb_re2::SparseSetT<void>::contains(int) const (sparse_set.h:227)
   by duckdb_re2::SparseSetT<void>::InsertInternal(bool, int) (sparse_set.h:156)
   by duckdb_re2::SparseSetT<void>::insert(int) (sparse_set.h:133)
   by duckdb_re2::AddToQueue(duckdb_re2::SparseSetT<void>*, int) (prog.cc:138)
   by duckdb_re2::Prog::Optimize() (prog.cc:230)
   by duckdb_re2::Compiler::Finish(duckdb_re2::Regexp*) (compile.cc:1172)
   by duckdb_re2::Compiler::Compile(duckdb_re2::Regexp*, bool, long) (compile.cc:1156)
   by duckdb_re2::Regexp::CompileToProg(long) (compile.cc:1203)
   by duckdb_re2::RE2::Init(...) (re2.cc:257)
   by duckdb_re2::RE2::RE2(...) (re2.cc:156)
   by duckdb::make_uniq<duckdb_re2::RE2, ...>(...) (helper.hpp:77)
   by duckdb::RegexpMatchesBindData::RegexpMatchesBindData(...) (regexp.cpp:81)
 Uninitialised value was created by a heap allocation
   at operator new(unsigned long)
   by std::__new_allocator<int>::allocate(unsigned long, void const*) (new_allocator.h:151)
   by duckdb_re2::PODArray<int>::PODArray(int) (pod_array.h:28)
   by duckdb_re2::SparseSetT<void>::SparseSetT(int) (sparse_set.h:241)
   by duckdb_re2::Prog::Optimize() (prog.cc:225)
```

**The bundled RE2 kept its guard.**
`MaybeInitializeMemory()` at `sparse_array.h:250` and `sparse_set.h:175` is word for word that of `google/re2`, tag `2023-03-01` and `main`:
a MemorySanitizer build unpoisons the array, a build with `RE2_ON_VALGRIND` fills it, and any other build does neither.
The reads are RE2's design and not a fault: `contains()` accepts what it read only if the dense array points back.

**The fill is small.**
Counted in a copy of RE2 that adds up `max - min` in the fill, at 4 bytes an entry:

* `[a-z]+`, a program of 6 instructions: 144 bytes when compiled, 96 at the first match.
* `^([a-z]+)-([0-9]+)$`, 11 instructions: 296 bytes, then none.
* `[[:alpha:]]{1,50}@(foo|bar|baz)[.]com`, 117 instructions: 2,840 bytes, then 1,872.
* `\pL{1,100}`, 119,403 instructions: 2.5 MB, then 1.0 MB.

## To replicate

```sh
experiments/2026-12-29-re2-sparse-arrays/run.sh <workdir>
```

[`run.sh`](run.sh) downloads the three clients, takes the package's tree at 88457b6e2c,
builds with [`Makefile`](Makefile) (`-O0 -g1` for the engine, `-O1 -g` for RE2 alone), and leaves each valgrind log in the work directory.
The engine's objects of the recorded run came from an earlier call of the same `Makefile` rules.
The runs of RE2 alone on upstream's three commits took the sources from a `duckdb/duckdb` checkout at each:

```sh
g++ -std=c++17 -O1 -g -Ithird_party/re2 -o re2_only re2_only.cpp third_party/re2/re2/*.cc third_party/re2/util/*.cc -lpthread
valgrind --track-origins=yes --error-exitcode=1 ./re2_only
```
