-module(metamon_tests).

%% The test functions of a project one at a time, for
%% `gleam run -m metamon/mutation -- run`.
%%
%% `map/0` runs each test alone with the modules under `src/` measured by
%% `cover` and writes which lines each test reaches and how long it took.
%% `run/0` runs only the tests given, fastest first, and stops at the first
%% that fails, so that a mutant does not wait for the whole suite. Both run
%% in a fresh `erl` started in the project, with the paths of its built
%% packages.
%%
%% A test is an exported function of a test module whose name ends in
%% `_test` and that takes no arguments, as eunit finds it. A generator
%% (`_test_`) is not run here; `gleam test` still runs it.

-export([map/0, run/0]).

%% Plain arguments: the file to write, the package, this share and the
%% number of shares, the modules to measure, `--` and the test modules. A
%% share K of N runs every N-th test, starting at the K-th counted from 0,
%% so that copies of the project can map the tests in parallel; the indices
%% are those of the whole list. Writes one line per test,
%% "test<TAB>index<TAB>module<TAB>function<TAB>microseconds<TAB>status",
%% then one line per line of a measured module,
%% "line<TAB>module<TAB>line<TAB>index,index,...", listing the tests that
%% reach it; a line no test reaches has an empty list. Halts with 0 when
%% every test passed alone, 10 when one did not, and 2 when measuring failed.
map() ->
    try
        io:setopts(standard_io, [binary, {encoding, utf8}]),
        io:setopts(standard_error, [{encoding, utf8}]),
        [Output, Package, Share, Shares | Rest] = init:get_plain_arguments(),
        {Measured, ["--" | TestModules]} =
            lists:splitwith(fun(A) -> A =/= "--" end, Rest),
        Counter = instrument([list_to_atom(N) || N <- Measured]),
        {ok, _} = application:ensure_all_started(list_to_atom(Package)),
        Tests = tests([list_to_atom(T) || T <- TestModules]),
        Sink = null_group_leader(),
        %% Counted code runs slower, several times so under `cover`, so each
        %% test gets 500 seconds, as `coverage` gives it.
        Runs = lists:map(
            fun({Index, {M, F}}) ->
                reset(Counter),
                Started = erlang:monotonic_time(microsecond),
                Status = run_one(M, F, 500000, Sink),
                Elapsed = erlang:monotonic_time(microsecond) - Started,
                Reached = [Key || {Key, Calls} <- counts(Counter), Calls > 0],
                {Index, M, F, Elapsed, Status, Reached}
            end,
            [{I, T} || {I, T} <- lists:zip(lists:seq(0, length(Tests) - 1), Tests),
                       I rem list_to_integer(Shares) =:= list_to_integer(Share)]),
        ByLine = lists:foldl(
            fun({Index, _, _, _, _, Reached}, Acc) ->
                lists:foldl(fun(Key, A) ->
                                maps:update_with(Key, fun(L) -> [Index | L] end,
                                                 [Index], A)
                            end, Acc, Reached)
            end, #{}, Runs),
        Executable = lists:usort([Key || {Key, _} <- counts(Counter)]),
        TestLines = [io_lib:format("test\t~B\t~s\t~s\t~B\t~s~n",
                                   [Index, M, F, Elapsed, Status])
                     || {Index, M, F, Elapsed, Status, _} <- Runs],
        LineLines = [io_lib:format("line\t~s\t~B\t~s~n",
                                   [Module, Line,
                                    lists:join(",", [integer_to_list(I)
                                                     || I <- lists:reverse(
                                                               maps:get({Module, Line}, ByLine, []))])])
                     || {Module, Line} <- Executable],
        ok = file:write_file(Output, [TestLines, LineLines]),
        Failed = [{M, F, Status} || {_, M, F, _, Status, _} <- Runs, Status =/= pass],
        [io:format(standard_error, "~s:~s ~s when run alone~n", [M, F, Status])
         || {M, F, Status} <- Failed],
        erlang:halt(case Failed of [] -> 0; _ -> 10 end)
    catch
        Class:Reason:Stacktrace ->
            io:format(standard_error, "~p~n", [{Class, Reason, Stacktrace}]),
            erlang:halt(2)
    end.

%% Count the lines of Modules. On a runtime with native coverage each module
%% is compiled again from the abstract code in its BEAM file with line
%% counters, as `metamon_e2e` does, and its counts are read directly; reading
%% them through `cover` after every test took most of the time. Otherwise
%% `cover` measures the modules. A module that cannot be counted is named on
%% standard error and left out.
instrument(Modules) ->
    case code:coverage_support() of
        true ->
            {native, [M || M <- Modules, native_module(M)]};
        false ->
            cover:start(),
            Compiled = [{M, cover:compile_beam(M)} || M <- Modules],
            [io:format(standard_error, "cover cannot measure ~s: ~p~n", [M, E])
             || {M, {error, E}} <- Compiled],
            {cover, [M || {_, {ok, M}} <- Compiled]}
    end.

native_module(Module) ->
    try
        {ok, {Module, [{abstract_code, {raw_abstract_v1, Code}}]}} =
            beam_lib:chunks(code:which(Module), [abstract_code]),
        %% Gleam marks each function with a `-file` attribute for its
        %% `.gleam` file; without moving them into the annotations the
        %% compiler counts the lines of the generated `.erl`.
        Forms = epp:interpret_file_attribute(Code),
        {ok, Module, Binary} = compile:forms(
            Forms, [binary, return_errors, line_coverage, force_line_counters]),
        {module, Module} = code:load_binary(Module, code:which(Module), Binary),
        true
    catch
        Class:Reason ->
            io:format(standard_error, "cannot count the lines of ~s: ~p~n",
                      [Module, {Class, Reason}]),
            false
    end.

reset({native, Modules}) ->
    [code:reset_coverage(M) || M <- Modules],
    ok;
reset({cover, _}) ->
    ok = cover:reset().

%% {{Module, Line}, Calls} for every executable line of the counted modules.
counts({native, Modules}) ->
    [{{M, Line}, Calls} || M <- Modules,
                          {Line, Calls} <- code:get_coverage(line, M),
                          Line > 0];
counts({cover, Modules}) ->
    [{{M, Line}, Calls} || M <- Modules,
                          {ok, Counts} <- [cover:analyse(M, calls, line)],
                          {{_, Line}, Calls} <- Counts,
                          Line > 0].

%% Plain arguments: the package, then one "module:function:milliseconds" per
%% test, in the order to run them. Halts with 0 when every test passes, 10 at
%% the first that fails and 11 at the first that runs past its milliseconds,
%% after printing that test's argument on a line of its own, and with 2 when
%% the tests could not be started. Any other status, such as 1 when `erl`
%% cannot evaluate `run/0`, means the tests did not run.
run() ->
    Tests = try
        [Package | Specs] = init:get_plain_arguments(),
        {ok, _} = application:ensure_all_started(list_to_atom(Package)),
        [parse_spec(Spec) || Spec <- Specs]
    catch
        Class:Reason:Stacktrace ->
            io:format(standard_error, "~p~n", [{Class, Reason, Stacktrace}]),
            erlang:halt(2)
    end,
    Sink = null_group_leader(),
    run_each(Tests, Sink).

run_each([], _) ->
    erlang:halt(0);
run_each([{M, F, Limit} | Rest], Sink) ->
    case run_one(M, F, Limit, Sink) of
        pass ->
            run_each(Rest, Sink);
        Stopped ->
            io:format("~s:~s:~B~n", [M, F, Limit]),
            erlang:halt(case Stopped of fail -> 10; timeout -> 11 end)
    end.

parse_spec(Spec) ->
    [M, F, Limit] = string:split(Spec, ":", all),
    {list_to_atom(M), list_to_atom(F), list_to_integer(Limit)}.

%% Every exported `_test` function of arity 0 of each module, in the order
%% the module exports them.
tests(Modules) ->
    [{M, F}
     || M <- Modules,
        {module, M} =:= code:ensure_loaded(M),
        {F, 0} <- M:module_info(exports),
        lists:suffix("_test", atom_to_list(F))].

%% Run M:F() in a process of its own, as eunit does, with its output thrown
%% away. Returns pass, fail or timeout.
run_one(M, F, Limit, Sink) ->
    {Pid, Ref} = spawn_monitor(fun() ->
        group_leader(Sink, self()),
        M:F(),
        exit(normal)
    end),
    receive
        {'DOWN', Ref, process, Pid, normal} -> pass;
        {'DOWN', Ref, process, Pid, _} -> fail
    after Limit ->
        erlang:demonitor(Ref, [flush]),
        exit(Pid, kill),
        timeout
    end.

%% An IO server that accepts every write and has nothing to read.
null_group_leader() ->
    spawn(fun null_loop/0).

null_loop() ->
    receive
        {io_request, From, ReplyAs, Request} ->
            From ! {io_reply, ReplyAs, null_reply(Request)},
            null_loop();
        _ ->
            null_loop()
    end.

null_reply({put_chars, _, _}) -> ok;
null_reply({put_chars, _}) -> ok;
null_reply({put_chars, _, _, _, _}) -> ok;
null_reply({put_chars, _, _, _}) -> ok;
null_reply({setopts, _}) -> ok;
null_reply(getopts) -> [];
null_reply({requests, Requests}) ->
    lists:foldl(fun(R, _) -> null_reply(R) end, ok, Requests);
null_reply({get_chars, _, _, _}) -> eof;
null_reply({get_chars, _, _}) -> eof;
null_reply({get_line, _, _}) -> eof;
null_reply({get_line, _}) -> eof;
null_reply({get_until, _, _, _, _, _}) -> eof;
null_reply({get_until, _, _, _, _}) -> eof;
null_reply({get_until, _, _, _}) -> eof;
null_reply(_) -> {error, enotsup}.
