-module(metamon_tests).

%% The test functions of a project one at a time, for
%% `gleam run -m metamon/mutation -- run`.
%%
%% `map/0` runs each test alone with the modules under `src/` measured by
%% `cover` and writes which lines each test reaches and how long it took.
%% `run/0` runs only the tests given, fastest first, and stops at the first
%% that fails, so that a mutant does not wait for the whole suite. Both run
%% in a fresh `erl` started in the project, with the paths of its built
%% packages. `serve/0` runs tests as `run/0` does, for one mutant after
%% another, in a runtime that stays.
%%
%% A test is an exported function of a test module whose name ends in
%% `_test` and that takes no arguments, as eunit finds it. A generator
%% (`_test_`) is not run here; `gleam test` still runs it.

-export([map/0, run/0, serve/0, native/1]).

%% Plain arguments: the file to write, the package, this share and the
%% number of shares, the modules to measure, `--` and the test modules. A
%% share K of N runs every N-th test, starting at the K-th counted from 0,
%% so that copies of the project can map the tests in parallel; the indices
%% are those of the whole list. Writes one line per test,
%% "test<TAB>index<TAB>module<TAB>function<TAB>microseconds<TAB>status<TAB>effect<TAB>reductions",
%% where the effect is what `watch/1` saw the test do and the reductions are
%% those its process took, 0 for a test that did not pass, then one line per line
%% of a measured module, "line<TAB>module<TAB>line<TAB>index,index,...",
%% listing the tests that reach it; a line no test reaches has an empty list.
%% "start<TAB>module<TAB>line" is a line that ran before the first test, and
%% "generator<TAB>module" a test module with an eunit generator. Halts with 0
%% when every test passed alone, 10 when one did not, and 2 when measuring
%% failed.
map() ->
    try
        io:setopts(standard_io, [binary, {encoding, utf8}]),
        io:setopts(standard_error, [{encoding, utf8}]),
        [Output, Package, Share, Shares | Rest] = init:get_plain_arguments(),
        {Measured, ["--" | TestModules]} =
            lists:splitwith(fun(A) -> A =/= "--" end, Rest),
        Counter = instrument([list_to_atom(N) || N <- Measured]),
        {ok, _} = application:ensure_all_started(list_to_atom(Package)),
        Loaded = [list_to_atom(T) || T <- TestModules],
        Tests = tests(Loaded),
        Sink = null_group_leader(),
        AtStart = [Key || {Key, Calls} <- counts(Counter), Calls > 0],
        read_active_mutant(),
        trace_effects(),
        %% Counted code runs slower, several times so under `cover`, so each
        %% test gets 500 seconds, as `coverage` gives it.
        Runs = lists:map(
            fun({Index, {M, F}}) ->
                reset(Counter),
                Started = erlang:monotonic_time(microsecond),
                {Status, Effect, Work} = watch_work(M, F, {500000, 500000, 0}, Sink),
                Elapsed = erlang:monotonic_time(microsecond) - Started,
                Reached = [Key || {Key, Calls} <- counts(Counter), Calls > 0],
                {Index, M, F, Elapsed, Status, Effect, Work, Reached}
            end,
            [{I, T} || {I, T} <- lists:zip(lists:seq(0, length(Tests) - 1), Tests),
                       I rem list_to_integer(Shares) =:= list_to_integer(Share)]),
        ByLine = lists:foldl(
            fun({Index, _, _, _, _, _, _, Reached}, Acc) ->
                lists:foldl(fun(Key, A) ->
                                maps:update_with(Key, fun(L) -> [Index | L] end,
                                                 [Index], A)
                            end, Acc, Reached)
            end, #{}, Runs),
        Executable = lists:usort([Key || {Key, _} <- counts(Counter)]),
        TestLines = [io_lib:format("test\t~B\t~s\t~s\t~B\t~s\t~s\t~B~n",
                                   [Index, M, F, Elapsed, Status, Effect, Work])
                     || {Index, M, F, Elapsed, Status, Effect, Work, _} <- Runs],
        StartLines = [io_lib:format("start\t~s\t~B~n", [Module, Line])
                      || {Module, Line} <- AtStart],
        Generators = [io_lib:format("generator\t~s~n", [M])
                      || M <- Loaded, has_generator(M)],
        LineLines = [io_lib:format("line\t~s\t~B\t~s~n",
                                   [Module, Line,
                                    lists:join(",", [integer_to_list(I)
                                                     || I <- lists:reverse(
                                                               maps:get({Module, Line}, ByLine, []))])])
                     || {Module, Line} <- Executable],
        ok = file:write_file(Output, [TestLines, LineLines, StartLines, Generators]),
        Failed = [{M, F, Status} || {_, M, F, _, Status, _, _, _} <- Runs, Status =/= pass],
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

%% Plain arguments: the package, then one test per argument, in the order to
%% run them. Halts with 0 when every test passes, 10 at the first that fails,
%% 11 at the first that waits past its milliseconds, 12 at the first that
%% works without end and 13 at the first that still computes after the
%% milliseconds it has for that, after printing that test's argument on a
%% line of its own, and with 2 when the tests could not be started. Any other status,
%% such as 1 when `erl` cannot evaluate `run/0`, means the tests did not run.
%%
%% A test is "module:function:wait:compute:reductions". The reductions are
%% those its process took without a mutant, as `map/0` wrote them, and 0
%% turns off everything that follows from them.
%%
%% The runtime counts the work of a process in reductions, about one for each
%% call of a function. A test that only computes takes as many on a busy
%% machine as on an idle one, so they tell a test that never ends from one
%% that the machine slowed down, which the clock cannot. A test that took
%% `?WORK_TIMES` times its reductions, and `?WORK_FLOOR` at least, works
%% without end.
%%
%% The clock is for a test that waits. One that is past `wait` milliseconds
%% and has taken fewer reductions than it took alone is waiting for
%% something, and it has run past its time. One that has taken more is still
%% computing and may go on until `compute` milliseconds.
run() ->
    Tests = try
        [Package | Specs] = init:get_plain_arguments(),
        {ok, _} = application:ensure_all_started(list_to_atom(Package)),
        %% Before the first test, so that a test that changes the
        %% environment does not change the mutant.
        read_active_mutant(),
        [{Spec, parse_spec(Spec)} || Spec <- Specs]
    catch
        Class:Reason:Stacktrace ->
            io:format(standard_error, "~p~n", [{Class, Reason, Stacktrace}]),
            erlang:halt(2)
    end,
    Sink = null_group_leader(),
    run_each(Tests, Sink).

run_each([], _) ->
    erlang:halt(0);
run_each([{Spec, {M, F, Limits}} | Rest], Sink) ->
    case run_one(M, F, Limits, Sink) of
        pass ->
            run_each(Rest, Sink);
        Stopped ->
            io:format("~s~n", [Spec]),
            erlang:halt(case Stopped of
                fail -> 10;
                timeout -> 11;
                endless -> 12;
                overtime -> 13
            end)
    end.

%% The test and its limits: {Wait, Compute, Reductions}.
parse_spec(Spec) ->
    [M, F, Wait, Compute, Reductions] = string:split(Spec, ":", all),
    {list_to_atom(M), list_to_atom(F),
     {list_to_integer(Wait), list_to_integer(Compute), list_to_integer(Reductions)}}.

%% A test works without end when it took this many times the reductions it
%% took alone.
-define(WORK_TIMES, 100).

%% And at least this many, which a loop that only counts takes in a tenth of
%% a second and one that copies a binary in each round in four. Loading a
%% module or filling a cache on the first call takes far fewer, so a test
%% that is small alone does not count as endless for that.
-define(WORK_FLOOR, 100000000).

%% Milliseconds between two readings of the reductions of a test.
-define(WORK_POLL, 10).

%% Words of heap, 32 MiB on a 64-bit runtime, past which a process counts as
%% one that took much memory. A process that grew to twice as much before it
%% ended did not slow the tests after it.
-define(LARGE_HEAP, 4194304).

%% Plain argument: the package. Runs the tests of one request after another
%% in this runtime, so that a mutant built into the modules does not wait for
%% a runtime to start. A request is a line on standard input,
%% "id number spec spec ...": the number of the active mutant and the tests
%% as `run/0` takes them. The answer is a line on standard output,
%% "metamon-resident id clean 0" when every test passed and
%% "metamon-resident id clean 10 spec" for the first test that failed. The
%% first line is "metamon-resident ready clean".
%%
%% A fresh runtime has the number of its mutant from the start. This one
%% starts the package and loads every module with no mutant active, so code
%% that runs then and reaches a mutated expression could keep another result
%% than in a fresh runtime. Each of those expressions reads the number, and
%% the reads are counted: after one the first line is
%% "metamon-resident ready startup" and the runtime halts.
%%
%% Every test is watched as `map/0` watches it. A test that did more than
%% compute and read environment variables may have left something behind
%% that the tests of a fresh runtime would not find, so the answer is
%% "metamon-resident id dirty" and the runtime halts.
%%
%% So it is for a test that waits past its milliseconds. A test took up to
%% half as long again here as in a fresh runtime, so a fresh one could still
%% see it end in time.
%%
%% A test that works without end, as `run/0` tells it, does so in a fresh
%% runtime too when it only computes, since it takes the same reductions
%% there. The answer is "metamon-resident id spent 12 spec" and the runtime
%% halts, because the process of that test was killed. With 13 in place of
%% 12 the test still computed after the milliseconds it has for that, which
%% are so many that the half a fresh runtime is faster does not matter.
%%
%% Two things stay behind that the watch does not see. A process that the
%% runtime stops for the memory it takes slows the tests after it: the same
%% test then took about twice as long, which is enough to run past its
%% milliseconds. And an atom that a test makes is there for every test
%% after it. So after a test whose process was killed, in which a process
%% grew past `?LARGE_HEAP`, or that left more atoms than there were, the
%% answer says "spent" in place of "clean" and the runtime halts. The answer
%% itself counts, since no such test ran before it. The runtime also halts
%% when its input ends.
serve() ->
    %% With `-noinput` nothing else reads the input.
    Port = open_port({fd, 0, 1}, [binary, {line, 65536}, eof]),
    Owner = self(),
    %% Without the process that runs the tests no answer would come.
    Runner = spawn_link(fun() ->
        try serve_start(Owner)
        catch
            Class:Reason:Stacktrace ->
                io:format(standard_error, "~p~n", [{Class, Reason, Stacktrace}]),
                erlang:halt(2)
        end
    end),
    serve_io(Port, Runner, []).

%% Passes each line of the input to Runner and writes its answers.
serve_io(Port, Runner, Partial) ->
    receive
        {Port, {data, {noeol, Chunk}}} ->
            serve_io(Port, Runner, [Chunk | Partial]);
        {Port, {data, {eol, Chunk}}} ->
            Runner ! {request, iolist_to_binary(lists:reverse([Chunk | Partial]))},
            serve_io(Port, Runner, []);
        {Port, eof} ->
            erlang:halt(0);
        {answer, Fields, Then} ->
            %% On a line of its own, whatever a test wrote before it.
            port_command(Port, [<<"\nmetamon-resident ">>,
                                lists:join(<<" ">>, Fields), <<"\n">>]),
            case Then of
                halt -> erlang:halt(0);
                continue -> serve_io(Port, Runner, Partial)
            end
    end.

serve_start(Owner) ->
    [Package] = init:get_plain_arguments(),
    Reads = count_mutant_reads(),
    {ok, _} = application:ensure_all_started(list_to_atom(Package)),
    %% Loads every module, which runs the code they have for that.
    trace_effects(),
    case mutant_reads(Reads) of
        0 ->
            ok;
        _ ->
            Owner ! {answer, [<<"ready">>, <<"startup">>], halt},
            receive after infinity -> ok end
    end,
    read_active_mutant(),
    %% A module with mutants built in reads the number of the active one on
    %% every mutated expression, and a traced call would slow each of them.
    %% Reading a term leaves nothing behind, and a test that wrote one ended
    %% the runtime, so every term here is one that a fresh runtime has too.
    erlang:trace_pattern({persistent_term, get, 2}, false, []),
    erlang:system_monitor(self(), [{large_heap, ?LARGE_HEAP}]),
    Owner ! {answer, [<<"ready">>, <<"clean">>], continue},
    serve_loop(Owner, null_group_leader()).

serve_loop(Owner, Sink) ->
    receive
        {request, Line} ->
            [Id, Number | Specs] = binary:split(Line, <<" ">>, [global, trim_all]),
            set_active_mutant(binary_to_list(Number)),
            case serve_each(Specs, Sink, clean) of
                dirty ->
                    Owner ! {answer, [Id, <<"dirty">>], halt},
                    %% Nothing more runs here.
                    receive after infinity -> ok end;
                {clean, Fields} ->
                    Owner ! {answer, [Id, <<"clean">> | Fields], continue},
                    serve_loop(Owner, Sink);
                {spent, Fields} ->
                    Owner ! {answer, [Id, <<"spent">> | Fields], halt},
                    receive after infinity -> ok end
            end
    end.

%% Counts the calls that read the number of the active mutant from now on.
%% The counter is one of the runtime, so it counts in every process.
count_mutant_reads() ->
    case code:ensure_loaded(metamon_schema_ffi) of
        {module, Module} ->
            case erlang:function_exported(Module, added_by_metamon, 0) of
                true ->
                    erlang:trace_pattern({Module, active, 0}, true, [call_count]),
                    {counted, Module};
                false ->
                    none
            end;
        _ ->
            none
    end.

%% The number of calls since `count_mutant_reads/0`, which stops the count.
mutant_reads(none) ->
    0;
mutant_reads({counted, Module}) ->
    {call_count, Calls} = erlang:trace_info({Module, active, 0}, call_count),
    erlang:trace_pattern({Module, active, 0}, false, [call_count]),
    Calls.

%% The fields of the answer for Specs after `clean` or `spent`, or dirty.
%% Left says whether a test so far left the runtime slower or with another
%% atom.
serve_each([], _, Left) ->
    {Left, [<<"0">>]};
serve_each([Spec | Rest], Sink, Left) ->
    %% A test can be slower here than in a fresh runtime, so the clock only
    %% says that a fresh one has to run it. The reductions are the same.
    {M, F, {Wait, _, Alone}} = parse_spec(binary_to_list(Spec)),
    Limits = {Wait, Wait, Alone},
    Atoms = erlang:system_info(atom_count),
    {Status, Effect} = watch_reason(M, F, Limits, Sink),
    Made = erlang:system_info(atom_count) =/= Atoms,
    After = case {Status, grew_large()} of
        {{fail, killed}, _} -> spent;
        {_, true} -> spent;
        _ when Made -> spent;
        _ -> Left
    end,
    case Status of
        _ when Effect =/= closed, Effect =/= getenv -> dirty;
        %% An atom stays for good, and a fresh runtime that runs the tests
        %% after this one would not have it. A test that fails ends the run.
        pass when Made -> dirty;
        timeout -> dirty;
        endless -> {spent, [<<"12">>, Spec]};
        overtime -> dirty;
        pass -> serve_each(Rest, Sink, After);
        {fail, _} -> {After, [<<"10">>, Spec]}
    end.

%% Whether the runtime reported a process with a large heap since the last
%% call.
grew_large() ->
    receive
        {monitor, _, large_heap, _} ->
            grew_large(),
            true
    after 0 ->
        false
    end.

%% Every exported `_test` function of arity 0 of each module, in the order
%% the module exports them.
tests(Modules) ->
    [{M, F}
     || M <- Modules,
        {module, M} =:= code:ensure_loaded(M),
        {F, 0} <- M:module_info(exports),
        lists:suffix("_test", atom_to_list(F))].

has_generator(M) ->
    {module, M} =:= code:ensure_loaded(M) andalso
        lists:any(fun({F, _}) -> lists:suffix("_test_", atom_to_list(F)) end,
                  M:module_info(exports)).

%% Run M:F() in a process of its own, as eunit does, with its output thrown
%% away. Limits are those of `parse_spec/1`. Returns pass, fail, timeout,
%% endless or overtime.
run_one(M, F, Limits, Sink) ->
    case run_reason(M, F, Limits, Sink, fun() -> ok end, fun() -> ok end) of
        {fail, _} -> fail;
        Status -> Status
    end.

%% As `run_one/4`, with the reason the process of a failed test ended for:
%% pass, {fail, Reason}, timeout, endless or overtime. The process of the test calls
%% Prepare before the test and Finish after one that returned.
run_reason(M, F, Limits, Sink, Prepare, Finish) ->
    {Pid, Ref} = spawn_monitor(fun() ->
        group_leader(Sink, self()),
        Prepare(),
        M:F(),
        Finish(),
        exit(normal)
    end),
    Reader = read_work(Pid, Limits),
    Status = await(Pid, Ref, Limits, erlang:monotonic_time(millisecond), 0),
    forget_work(Reader, Pid),
    Status.

%% Waits for the test in Pid, which Started at that reading of the clock in
%% milliseconds and took Used reductions at the last reading of them.
await(Pid, Ref, {Wait, Compute, Alone} = Limits, Started, Used) ->
    Computes = Alone > 0 andalso Used >= Alone,
    Limit = case Computes of
        true -> max(Wait, Compute);
        false -> Wait
    end,
    Left = max(0, Limit - (erlang:monotonic_time(millisecond) - Started)),
    receive
        {'DOWN', Ref, process, Pid, normal} ->
            pass;
        {'DOWN', Ref, process, Pid, Reason} ->
            {fail, Reason};
        {metamon_work, Pid, Now} when Now > ?WORK_TIMES * Alone, Now > ?WORK_FLOOR ->
            stop(Pid, Ref),
            endless;
        {metamon_work, Pid, Now} ->
            await(Pid, Ref, Limits, Started, Now)
    after Left ->
        stop(Pid, Ref),
        case Computes of
            true -> overtime;
            false -> timeout
        end
    end.

stop(Pid, Ref) ->
    erlang:demonitor(Ref, [flush]),
    exit(Pid, kill).

%% Starts a process that sends the reductions of Pid to this one every
%% `?WORK_POLL` milliseconds, unless the limits have none to compare them
%% with. The reading waits for the process it reads, so the process that
%% watches the clock does not read them itself.
read_work(_, {_, _, 0}) ->
    none;
read_work(Pid, _) ->
    To = self(),
    spawn_monitor(fun() -> read_work_loop(Pid, To) end).

read_work_loop(Pid, To) ->
    receive after ?WORK_POLL -> ok end,
    case erlang:process_info(Pid, reductions) of
        {reductions, Used} ->
            To ! {metamon_work, Pid, Used},
            read_work_loop(Pid, To);
        undefined ->
            ok
    end.

%% Ends the process of `read_work/2` and drops what it sent, so that a
%% runtime that runs many tests keeps none of it.
forget_work(none, _) ->
    ok;
forget_work({Reader, Ref}, Pid) ->
    exit(Reader, kill),
    receive {'DOWN', Ref, process, Reader, _} -> ok end,
    drop_work(Pid).

drop_work(Pid) ->
    receive
        {metamon_work, Pid, _} -> drop_work(Pid)
    after 0 ->
        ok
    end.

%% The result of `run_one/4`, and what the test did apart from computing:
%%
%% closed  nothing, so its result depends only on the code it runs
%% getenv  it read environment variables
%% setenv  it changed them
%% open    it could read or change something outside its own process, or got
%%         a value that differs between runs
%%
%% With the reductions the process of a test that passed took, and 0 for any
%% other. The process reads them itself, after the test, when nothing it
%% does is watched any more.
watch_work(M, F, Limits, Sink) ->
    To = self(),
    Tag = make_ref(),
    Watched = watch_reason(M, F, Limits, Sink, fun() ->
        erlang:trace(self(), false, [call, send, procs]),
        {reductions, Work} = erlang:process_info(self(), reductions),
        To ! {Tag, Work}
    end),
    Work = receive {Tag, Taken} -> Taken after 0 -> 0 end,
    case Watched of
        {pass, Effect} -> {pass, Effect, Work};
        {{fail, _}, Effect} -> {fail, Effect, 0};
        {Status, Effect} -> {Status, Effect, 0}
    end.

%% As `watch_work/4`, with the result of `run_reason/6` and no reductions.
watch_reason(M, F, Limits, Sink) ->
    watch_reason(M, F, Limits, Sink, fun() -> ok end).

watch_reason(M, F, Limits, Sink, Finish) ->
    Watcher = spawn_link(fun() -> watch(Sink, closed) end),
    Status = run_reason(M, F, Limits, Sink, fun() ->
        erlang:trace(self(), true, [call, send, procs, {tracer, Watcher}])
    end, Finish),
    Ref = erlang:trace_delivered(all),
    receive {trace_delivered, all, Ref} -> ok end,
    Watcher ! {effect, self()},
    receive {effect, Watcher, Effect} -> {Status, Effect} end.

%% Collects the effect of one test from its trace. Once the test is open
%% nothing else matters, so the trace is turned off.
watch(Sink, Effect) ->
    receive
        {effect, From} ->
            From ! {effect, self(), Effect};
        Event ->
            case {effect(Event, Sink), Effect} of
                {none, _} -> watch(Sink, Effect);
                {_, open} -> watch(Sink, open);
                {getenv, setenv} -> watch(Sink, setenv);
                {open, _} ->
                    %% The process may have ended already.
                    try erlang:trace(element(2, Event), false, [all])
                    catch error:badarg -> ok
                    end,
                    watch(Sink, open);
                {New, _} -> watch(Sink, New)
            end
    end.

effect({trace, _, send, _, Sink}, Sink) -> none;
effect({trace, _, send, _, _}, _) -> open;
effect({trace, _, send_to_non_existing_process, _, _}, _) -> open;
effect({trace, _, call, {os, F, _}}, _) when F =:= getenv; F =:= env -> getenv;
effect({trace, _, call, {os, F, _}}, _) when F =:= putenv; F =:= unsetenv -> setenv;
effect({trace, _, call, _}, _) -> open;
effect({trace, _, spawn, _, _}, _) -> open;
effect(_, _) -> none.

%% The modules of kernel, stdlib and the runtime that only compute. A call to
%% any other module that comes with Erlang counts as an effect. An effect of
%% `erts_internal` starts at a function of `erlang`, which is traced there.
-define(PURE, [array, base64, binary, dict, digraph, erl_anno, erl_parse,
               erl_scan, error_handler, filename, gb_sets, gb_trees, io,
               io_lib, io_lib_format, io_lib_fread, io_lib_pretty, json,
               lists, maps, math, orddict, ordsets, proplists, queue, re,
               sets, string, unicode, unicode_util, uri_string, zlib,
               erlang, erts_internal, crypto, calendar]).

%% The functions of `crypto` that give the same result for the same
%% arguments; the others can draw random bytes.
-define(PURE_CRYPTO, [hash, hash_init, hash_update, hash_final, hash_equals,
                      hash_info, mac, mac_init, mac_update, mac_final, macN,
                      mac_finalN, pbkdf2_hmac, exor, bytes_to_integer,
                      crypto_one_time, crypto_one_time_aead, crypto_init,
                      crypto_update, crypto_final, cipher_info, supports,
                      block_encrypt, block_decrypt]).

%% The built-in functions of `erlang` that read a clock, a name, a port or
%% another process, or that give a new value on every call.
-define(ERLANG_EFFECTS, [cancel_timer, date, halt, list_to_pid, list_to_ref, localtime,
                         memory, monotonic_time, now, open_port, ports,
                         process_info, processes, read_timer, register,
                         registered, send_after, start_timer, statistics,
                         system_flag, system_time, time, time_offset,
                         timestamp, unique_integer, universaltime,
                         unregister, whereis]).

%% Trace every call that makes a test open. All modules are loaded first,
%% because loading one is a message to the code server.
trace_effects() ->
    Applications = [kernel, stdlib, crypto],
    [application:load(A) || A <- Applications],
    Erlang = lists:append([Modules || A <- Applications,
                                      {ok, Modules} <- [application:get_key(A, modules)]]),
    Packages = [D || D <- code:get_path(), not lists:prefix(code:root_dir(), D)],
    Compiled = [list_to_atom(filename:basename(File, ".beam"))
                || D <- Packages, File <- filelib:wildcard("*.beam", D)],
    [code:ensure_loaded(M) || M <- Erlang ++ Compiled],
    Own = maps:from_keys(Compiled, true),
    [erlang:trace_pattern({M, '_', '_'}, true, [])
     || {M, _} <- code:all_loaded(),
        case Own of
            %% C code of a package can do anything.
            #{M := _} -> native(M);
            _ -> not lists:member(M, ?PURE)
        end],
    %% A module with mutants built in reads the number of the active one from
    %% this term on every mutated expression. The number never changes during
    %% a run, so reading it is not an effect.
    erlang:trace_pattern(
        {persistent_term, get, 2},
        [{['$1', '_'], [{'=/=', '$1', metamon_schema_active}], []}],
        []),
    [erlang:trace_pattern({erlang, F, '_'}, true, []) || F <- ?ERLANG_EFFECTS],
    [erlang:trace_pattern({crypto, F, A}, true, [])
     || code:ensure_loaded(crypto) =:= {module, crypto},
        {F, A} <- crypto:module_info(exports), not lists:member(F, ?PURE_CRYPTO)],
    ok.

%% Whether the loaded module M has functions written in C. The runtime
%% drops the `on_load` attribute of a module, so the functions tell.
%% Exported for its test.
native(M) ->
    try M:module_info(nifs) of
        Functions -> Functions =/= []
    catch
        %% A runtime that does not list them.
        error:_ -> false
    end.

%% The copies of a mutation run can hold `metamon_schema_ffi`, which reads the
%% number of the active mutant from the environment on its first call. That
%% call is made here, before the tests are watched, so that the read does not
%% count as an effect of the first test that reaches a mutant.
read_active_mutant() ->
    case code:ensure_loaded(metamon_schema_ffi) of
        {module, Module} ->
            %% A project can have a module of this name of its own.
            case erlang:function_exported(Module, added_by_metamon, 0) of
                true -> Module:active();
                false -> ok
            end;
        _ -> ok
    end.

%% Makes Number the active mutant for the tests that run from now on, as a
%% fresh runtime started with it in the environment has it.
set_active_mutant(Number) ->
    os:putenv("METAMON_SCHEMA_ACTIVE", Number),
    case code:ensure_loaded(metamon_schema_ffi) of
        {module, Module} ->
            case erlang:function_exported(Module, added_by_metamon, 0) of
                true ->
                    persistent_term:put(metamon_schema_active, list_to_integer(Number));
                false ->
                    ok
            end;
        _ ->
            ok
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
