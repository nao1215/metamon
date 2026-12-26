-module(mutation_test_ffi).
-export([on_erlang/1, home/0, read_term/1, in_directory/2, e2e_wanted/0,
         sleep/1, bump/1, gleam_version/0]).

on_erlang(Run) -> Run().

home() -> unicode:characters_to_binary(os:getenv("HOME", "")).

%% Reads the term that holds the number of the active mutant, or another one.
read_term(true) -> persistent_term:get(metamon_schema_active, 0);
read_term(false) -> persistent_term:get(metamon_test_other, 0).

%% Runs `Run` with `Directory` as the working directory of the whole runtime.
in_directory(Directory, Run) ->
    {ok, Old} = file:get_cwd(),
    ok = file:set_cwd(Directory),
    try Run() after ok = file:set_cwd(Old) end.

%% Whether the end-to-end run is asked for.
e2e_wanted() -> os:getenv("METAMON_E2E") =/= false.

sleep(Milliseconds) ->
    timer:sleep(Milliseconds),
    nil.

%% Adds one to the counter Name, which every process shares, and returns it.
bump(Name) ->
    Key = {mutation_test_counter, Name},
    Counter = case persistent_term:get(Key, undefined) of
        undefined ->
            New = atomics:new(1, []),
            persistent_term:put(Key, New),
            New;
        Known ->
            Known
    end,
    atomics:add_get(Counter, 1, 1).

%% What `gleam --version` prints.
gleam_version() ->
    unicode:characters_to_binary(string:trim(os:cmd("gleam --version"))).
