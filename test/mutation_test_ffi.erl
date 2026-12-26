-module(mutation_test_ffi).
-export([on_erlang/1, home/0, read_term/1]).

on_erlang(Run) -> Run().

home() -> unicode:characters_to_binary(os:getenv("HOME", "")).

%% Reads the term that holds the number of the active mutant, or another one.
read_term(true) -> persistent_term:get(metamon_schema_active, 0);
read_term(false) -> persistent_term:get(metamon_test_other, 0).
