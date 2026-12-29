# Build regex.cpp against the vendored engine, without R. run.sh is the caller.
#
#   SRC       src/ of a checkout of this package: the engine, but for RE2
#   RE2SRC    src/ to take RE2 from, by default SRC
#   RE2FLAGS  extra flags for RE2 alone
#   OUT, OBJ  the program to write, and the directory for the objects
#
# The source list is the package's own, src/include/sources.mk, and the include
# paths and defines are those of PKG_CPPFLAGS in src/Makevars.
RE2SRC ?= $(SRC)
RE2FLAGS ?=
HERE := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))
CXX = ccache g++
CXXFLAGS = -std=gnu++17 -O0 -g1 -fPIC -w

include $(SRC)/include/sources.mk
FLAGS := $(filter -D% -Iduckdb%,$(shell sed -n 's/^PKG_CPPFLAGS = //p' $(SRC)/Makevars | sed 's/-DDUCKDB_RSTRTMGR=[^ ]*//'))
flags = $(patsubst -Iduckdb%,-I$(1)/duckdb%,$(FLAGS))

ENGINE := $(addprefix $(OBJ)/engine/,$(filter-out duckdb/third_party/re2/%,$(SOURCES)))
RE2 := $(addprefix $(OBJ)/$(notdir $(OUT))/,$(filter duckdb/third_party/re2/%,$(SOURCES)))

$(OUT): $(HERE)regex.cpp $(OBJ)/libengine.a $(RE2)
	$(CXX) $(CXXFLAGS) $(call flags,$(SRC)) -o $@ $(HERE)regex.cpp $(RE2) $(OBJ)/libengine.a -lpthread -ldl

$(OBJ)/libengine.a: $(ENGINE)
	rm -f $@
	$(file >$(OBJ)/engine.rsp,$^)
	ar rcs $@ @$(OBJ)/engine.rsp

define rule
$(OBJ)/engine/%.o: $(SRC)/%.$(1)
	@mkdir -p $$(@D)
	$$(CXX) $$(CXXFLAGS) $$(call flags,$$(SRC)) -c -o $$@ $$<
$(OBJ)/$(notdir $(OUT))/%.o: $(RE2SRC)/%.$(1)
	@mkdir -p $$(@D)
	$$(CXX) $$(CXXFLAGS) $$(call flags,$$(RE2SRC)) $$(RE2FLAGS) -c -o $$@ $$<
endef
$(foreach e,cpp cc c,$(eval $(call rule,$(e))))
