-module(mutation_test_ffi).
-export([on_erlang/1, home/0, read_term/1, in_directory/2, e2e_wanted/0,
         sleep/1, bump/1, gleam_version/0, queue_worker_ends/0,
         late_reply/0, resident_start_fails/0, resident_answers/2,
         native_modules/0, bump_by/3, taken/1]).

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

%% What `metamon_ffi:parallel_queue/3` does when its worker ends without a
%% result: "raised", "returned", or "waits" when two seconds pass.
queue_worker_ends() ->
    Parent = self(),
    {Pid, Ref} = spawn_monitor(fun() ->
        Outcome = try metamon_ffi:parallel_queue([worker], [1], fun(_, _) -> exit(normal) end) of
            _ -> <<"returned">>
        catch
            _:_ -> <<"raised">>
        end,
        Parent ! {queue_worker_ends, Outcome}
    end),
    receive
        {queue_worker_ends, Outcome} ->
            erlang:demonitor(Ref, [flush]),
            Outcome;
        {'DOWN', Ref, process, Pid, _} ->
            <<"raised">>
    after 2000 ->
        erlang:demonitor(Ref, [flush]),
        exit(Pid, kill),
        <<"waits">>
    end.

%% What `metamon_ffi:resident_reply/3` gives after its deadline when the
%% answer and other lines are already there: "timeout" or "reply".
late_reply() ->
    Port = make_ref(),
    [self() ! {Port, {data, {eol, <<"a line of a test">>}}} || _ <- lists:seq(1, 3)],
    self() ! {Port, {data, {eol, <<"metamon-resident 7 clean 0">>}}},
    Answer = metamon_ffi:resident_reply(Port, <<"7">>, erlang:monotonic_time(millisecond) - 1),
    (fun Flush() -> receive {Port, _} -> Flush() after 0 -> ok end end)(),
    case Answer of
        timeout -> <<"timeout">>;
        {reply, _} -> <<"reply">>
    end.

%% Whether `metamon_ffi:resident_run/7` says that a fresh runtime has to
%% answer when the resident one cannot be started: an argument with a zero
%% byte is one that no program takes.
resident_start_fails() ->
    in_process(fun() ->
        {error, nil} =:= metamon_ffi:resident_run(
            <<"erl">>, [<<"a", 0, "b">>], <<".">>, [], 1, [<<"m:f:1">>], 1)
    end, false).

%% Compiles Sources, each {Module, Text}, as the package `resident_case` in
%% a directory of its own. Then asks `metamon_ffi:resident_run/7` for the tests of
%% each request, {Number, Tests}, in one process, as a copy of a mutation
%% run does. For each request, the answer and whether the process still
%% keeps the runtime after it.
resident_answers(Sources, Requests) ->
    Directory = filename:absname(
        "build/resident-case-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_path(Directory),
    Modules = [begin
        File = filename:join(Directory, binary_to_list(Name) ++ ".erl"),
        ok = file:write_file(File, Text),
        {ok, Module} = compile:file(File, [{outdir, Directory}, return_errors]),
        Module
    end || {Name, Text} <- Sources],
    ok = file:write_file(
        filename:join(Directory, "resident_case.app"),
        io_lib:format("~p.~n", [{application, resident_case,
                                 [{vsn, "1"}, {modules, Modules},
                                  {applications, [kernel, stdlib]}]}])),
    Arguments = [<<"-noinput">>, <<"-pa">>, unicode:characters_to_binary(Directory),
                 <<"-pa">>, unicode:characters_to_binary(
                                filename:dirname(code:which(metamon_tests))),
                 <<"-eval">>, <<"metamon_tests:serve().">>,
                 <<"-extra">>, <<"resident_case">>],
    Environment = [{<<"ERL_ZFLAGS">>, <<"+hmax 33554432 +hmaxib true">>},
                   {<<"METAMON_SCHEMA_ACTIVE">>, <<"0">>}],
    Where = unicode:characters_to_binary(Directory),
    Answers = in_process(fun() ->
        [begin
            Answer = metamon_ffi:resident_run(
                <<"erl">>, Arguments, Where, Environment, Number, Tests, 60),
            {Answer, is_tuple(get({metamon_resident, Where}))}
        end || {Number, Tests} <- Requests]
    end, []),
    ok = file:del_dir_r(Directory),
    Answers.

%% The value of Run in a process of its own, or Otherwise when it ends
%% without one. The ports of the process close with it.
in_process(Run, Otherwise) ->
    Parent = self(),
    {Pid, Ref} = spawn_monitor(fun() -> Parent ! {in_process, self(), Run()} end),
    receive
        {in_process, Pid, Value} ->
            receive {'DOWN', Ref, process, Pid, _} -> ok end,
            Value;
        {'DOWN', Ref, process, Pid, _} ->
            Otherwise
    end.

%% Whether `metamon_tests:native/1` tells a module with C code, `crypto`
%% when the runtime has it, from one without.
native_modules() ->
    WithC = case code:ensure_loaded(crypto) of
        {module, crypto} -> metamon_tests:native(crypto);
        _ -> true
    end,
    {WithC, metamon_tests:native(lists)}.

%% Keeps what a fake was called with under Name, in this process.
bump_by(Name, Tests, Seconds) ->
    Key = {mutation_test_taken, Name},
    put(Key, [{Tests, Seconds} | taken_so_far(Key)]),
    nil.

%% What `bump_by/3` kept under Name, in order, which it forgets.
taken(Name) ->
    Key = {mutation_test_taken, Name},
    Taken = taken_so_far(Key),
    erase(Key),
    lists:reverse(Taken).

taken_so_far(Key) ->
    case get(Key) of
        undefined -> [];
        Taken -> Taken
    end.
