-module(metamon_ffi).

-export([
    now_microseconds/0,
    codepoint_to_string/1,
    state_put/2,
    state_get/1,
    state_erase/1,
    identity/1,
    ieee_nan/0,
    ieee_positive_infinity/0,
    ieee_negative_infinity/0,
    ieee_smallest_positive_denormal/0,
    ieee_largest_finite/0,
    getenv/1,
    capture_panic/1,
    plain_arguments/0,
    parallel_map/2,
    parallel_queue/3,
    resident_run/7,
    resident_reply/3,
    monotonic_milliseconds/0,
    find_executable/1,
    run_command/4,
    run_inheriting/2,
    measure_coverage/0,
    progress_start/0,
    progress_mark/2,
    progress_end/0
]).

now_microseconds() ->
    erlang:system_time(microsecond).

codepoint_to_string(Codepoint) when is_integer(Codepoint) ->
    unicode:characters_to_binary([Codepoint]).

%% Process-dictionary-backed state used by metamon/annotate and
%% metamon/coverage. Each test process is independent on the BEAM, so
%% gleeunit's per-test isolation is preserved automatically.

state_put(Key, Value) ->
    erlang:put({metamon_state, Key}, Value),
    nil.

state_get(Key) ->
    case erlang:get({metamon_state, Key}) of
        undefined -> {error, nil};
        Value -> {ok, Value}
    end.

state_erase(Key) ->
    erlang:erase({metamon_state, Key}),
    nil.

%% identity/1 is used by the Gleam side to "trust" the shape of values
%% that the metamon runner itself put into process state. It is the
%% smallest possible escape hatch from the dynamic decoder dance and is
%% used only on the FFI seam.
identity(X) -> X.

%% IEEE 754 special-value constructors used by `generator.float_special`.
%%
%% Modern Erlang/OTP refuses to materialise non-finite IEEE 754 doubles
%% through every public conversion path: `<<F/float>>` patterns reject
%% NaN / ±Infinity bit patterns with `badmatch`, `binary_to_term/1`
%% rejects NEW_FLOAT_EXT bytes outside the finite range with `badarg`,
%% and `binary_to_float/1` accepts only standard textual literals. The
%% BEAM thus has no portable way to construct NaN or ±Infinity from
%% pure Erlang code; only NIFs or external term ports can introduce
%% them, and either is too heavy for a property-testing library.
%%
%% The compromise: on the BEAM we return finite sentinels for the
%% three non-finite values (NaN → 1.0/0.0 of pure ones at the largest
%% finite double, ±Infinity → ±largest finite double). The JavaScript
%% target keeps the genuine non-finite values via `Number.{NaN,
%% POSITIVE_INFINITY, NEGATIVE_INFINITY}`. Properties that depend on
%% the genuine non-finite values must run on the JavaScript target;
%% the `float_special` documentation calls out this asymmetry.

ieee_nan() ->
    %% Largest finite double. On the BEAM, NaN cannot be constructed
    %% portably, so callers see the same finite sentinel as
    %% `ieee_largest_finite/0`. JS callers get a real NaN.
    ieee_largest_finite().

ieee_positive_infinity() ->
    ieee_largest_finite().

ieee_negative_infinity() ->
    -ieee_largest_finite().

ieee_smallest_positive_denormal() ->
    %% Subnormal — exponent zero, mantissa non-zero. The standard
    %% `<<F/float>>` pattern *does* accept subnormals (only NaN /
    %% ±Infinity are rejected), so this round-trip is safe.
    <<F/float>> = <<0:1, 0:11, 1:52>>,
    F.

ieee_largest_finite() ->
    %% 1.7976931348623157e308 — the largest finite double.
    <<F/float>> = <<0:1, 16#7FE:11, ((1 bsl 52) - 1):52>>,
    F.

%% Read an environment variable as `{ok, Binary}`, or `{error, nil}` when it
%% is unset. Used for METAMON_RUNS_MULTIPLIER.
getenv(Name) ->
    case os:getenv(unicode:characters_to_list(Name)) of
        false -> {error, nil};
        Value -> {ok, unicode:characters_to_binary(Value)}
    end.

%% Run a thunk and return `{false, Value}` with its result, or
%% `{true, Message}` when it raises. A Gleam panic, `assert` or `let assert` carries its message in
%% the error map; any other error, throw or exit is formatted with `~p`.
capture_panic(Thunk) ->
    try Thunk() of
        Value -> {false, Value}
    catch
        error:#{gleam_error := _, message := Message} when is_binary(Message) ->
            {true, Message};
        _:Reason ->
            {true, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}
    end.

%% Mutation testing (metamon/mutation).

%% The arguments after `--` of `gleam run -m metamon/mutation -- ...`.
plain_arguments() ->
    [unicode:characters_to_binary(Argument) || Argument <- init:get_plain_arguments()].

%% Apply Fun to every item in its own process and return the results in order.
parallel_map(Items, Fun) ->
    Parent = self(),
    Refs = [begin
                Ref = make_ref(),
                spawn_link(fun() -> Parent ! {Ref, Fun(Item)} end),
                Ref
            end || Item <- Items],
    [receive {Ref, Result} -> Result end || Ref <- Refs].

%% Apply Fun to a worker and an item for every item and return {ok, Values}
%% in the order of the items. Each worker runs in a process of its own and
%% takes the next item that no worker has taken, so a worker with slow items
%% takes fewer of them. Fun returns {ok, Value} or {error, Reason}. After an
%% error no worker takes another item, and the first error in the order of
%% the items is returned. A worker that ends without its results would leave
%% the caller waiting, so that is an error of the caller.
parallel_queue(Workers, Items, Fun) ->
    Table = list_to_tuple(Items),
    Next = atomics:new(1, []),
    Parent = self(),
    Started = [begin
                   Ref = make_ref(),
                   {_, Monitor} = spawn_opt(
                       fun() -> Parent ! {Ref, take(Worker, Table, Next, Fun, [])} end,
                       [link, monitor]),
                   {Ref, Monitor}
               end || Worker <- Workers],
    Taken = lists:append([receive
                              {Ref, Results} ->
                                  erlang:demonitor(Monitor, [flush]),
                                  Results;
                              {'DOWN', Monitor, process, _, Reason} ->
                                  erlang:error({metamon_worker_ended, Reason})
                          end || {Ref, Monitor} <- Started]),
    Results = [Result || {_, Result} <- lists:keysort(1, Taken)],
    case [Error || {error, _} = Error <- Results] of
        [Error | _] -> Error;
        [] -> {ok, [Value || {ok, Value} <- Results]}
    end.

take(Worker, Table, Next, Fun, Taken) ->
    Size = tuple_size(Table),
    case atomics:add_get(Next, 1, 1) of
        Index when Index =< Size ->
            Result = Fun(Worker, element(Index, Table)),
            case Result of
                {error, _} -> atomics:put(Next, 1, Size);
                _ -> ok
            end,
            take(Worker, Table, Next, Fun, [{Index, Result} | Taken]);
        _ ->
            Taken
    end.

monotonic_milliseconds() ->
    erlang:monotonic_time(millisecond).

find_executable(Name) ->
    case os:find_executable(unicode:characters_to_list(Name)) of
        false -> {error, nil};
        Path -> {ok, unicode:characters_to_binary(Path)}
    end.

%% Run Executable with Arguments in Directory and return {ok, {Status, Output}}
%% with stdout and stderr combined, or {error, nil} when it is not on PATH.
run_command(Executable, Arguments, Directory, Environment) ->
    case os:find_executable(unicode:characters_to_list(Executable)) of
        false ->
            {error, nil};
        Path ->
            Port = open_port(
                {spawn_executable, Path},
                [{args, [unicode:characters_to_list(A) || A <- Arguments]},
                 {cd, unicode:characters_to_list(Directory)},
                 {env, [{unicode:characters_to_list(Name), unicode:characters_to_list(Value)}
                        || {Name, Value} <- Environment]},
                 exit_status, stderr_to_stdout, binary, hide, use_stdio]
            ),
            collect_output(Port, <<>>, <<>>, 0)
    end.

%% A mutant that prints in a loop must not fill the runner's memory, so only
%% the start and the end of the output are kept: a compile error is at the
%% start and the test summary at the end.
-define(OUTPUT_KEPT, 65536).

collect_output(Port, Head, Tail, Dropped) ->
    receive
        {Port, {data, Data}} when byte_size(Head) < ?OUTPUT_KEPT ->
            Room = ?OUTPUT_KEPT - byte_size(Head),
            case Data of
                <<Start:Room/binary, Rest/binary>> ->
                    keep_tail(Port, <<Head/binary, Start/binary>>, Tail, Rest, Dropped);
                _ ->
                    collect_output(Port, <<Head/binary, Data/binary>>, Tail, Dropped)
            end;
        {Port, {data, Data}} ->
            keep_tail(Port, Head, Tail, Data, Dropped);
        {Port, {exit_status, Status}} ->
            Gap = case Dropped of
                0 -> <<>>;
                _ -> iolist_to_binary(
                         io_lib:format("~n[~B bytes of output left out]~n", [Dropped]))
            end,
            {ok, {Status, <<Head/binary, Gap/binary, Tail/binary>>}}
    end.

keep_tail(Port, Head, Tail, Data, Dropped) ->
    Joined = <<Tail/binary, Data/binary>>,
    case byte_size(Joined) - ?OUTPUT_KEPT of
        Excess when Excess > 0 ->
            <<_:Excess/binary, Kept/binary>> = Joined,
            collect_output(Port, Head, Kept, Dropped + Excess);
        _ ->
            collect_output(Port, Head, Joined, Dropped)
    end.

%% Run Tests, each "module:function:wait:compute:reductions", with mutant
%% Number active in the resident runtime of Directory and return
%% {ok, {Status, Output}} as `metamon_tests:run/0` would give them in a fresh
%% runtime: 0, or 10 with the test that failed on a line, or 12 with the test
%% that took a hundred times its reductions. `metamon_tests:serve/0`
%% describes the runtime. The calling process starts it with Executable,
%% Arguments and Environment on the first call and keeps it, by Directory,
%% until the process ends.
%%
%% {error, nil} says that a fresh runtime could answer differently, so the
%% caller has to start one: the resident runtime did not start, it ended, a
%% test did more in it than compute or ran past its time, or the run
%% took more than Seconds. The runtime ends then and the next call starts
%% another. It also ends, after its answer, when a test took much memory or
%% made an atom.
resident_run(Executable, Arguments, Directory, Environment, Number, Tests, Seconds) ->
    Key = {metamon_resident, Directory},
    case resident(Key, Executable, Arguments, Directory, Environment) of
        {ok, Port, OsPid} ->
            Id = integer_to_binary(erlang:unique_integer([positive])),
            Request = lists:join(<<" ">>, [Id, integer_to_binary(Number) | Tests]),
            Deadline = erlang:monotonic_time(millisecond) + Seconds * 1000,
            try port_command(Port, [Request, <<"\n">>]) of
                true ->
                    resident_answer(Key, Port, OsPid,
                                    resident_reply(Port, Id, Deadline))
            catch
                error:badarg ->
                    resident_end(Key, Port, undefined),
                    {error, nil}
            end;
        error ->
            {error, nil}
    end.

resident_answer(_, _, _, {reply, [<<"clean">> | Fields]}) ->
    resident_status(Fields);
%% The runtime halts after an answer that says a test left it slower or with
%% another atom.
resident_answer(Key, Port, _, {reply, [<<"spent">> | Fields]}) ->
    resident_end(Key, Port, undefined),
    resident_status(Fields);
%% The runtime halts after it says that a test did more than compute.
resident_answer(Key, Port, _, {reply, [<<"dirty">> | _]}) ->
    resident_end(Key, Port, undefined),
    {error, nil};
resident_answer(Key, Port, _, ended) ->
    resident_end(Key, Port, undefined),
    {error, nil};
resident_answer(Key, Port, OsPid, _) ->
    resident_end(Key, Port, OsPid),
    {error, nil}.

resident_status([<<"0">>]) ->
    {ok, {0, <<>>}};
resident_status([Status, Spec]) ->
    {ok, {binary_to_integer(Status), <<Spec/binary, "\n">>}}.

%% Milliseconds a resident runtime may take to start, as long as a test run
%% gets to start a fresh one.
-define(RESIDENT_START, 30000).

%% The resident runtime of this process under Key, started when there is
%% none. A runtime that does not start is not tried again. Neither is one
%% that says anything but "clean" when it is ready, which is how it tells
%% that it would not answer as a fresh one.
resident(Key, Executable, Arguments, Directory, Environment) ->
    case get(Key) of
        {Port, OsPid} ->
            {ok, Port, OsPid};
        unavailable ->
            error;
        undefined ->
            case os:find_executable(unicode:characters_to_list(Executable)) of
                false ->
                    put(Key, unavailable),
                    error;
                Path ->
                    %% The system can refuse another program.
                    try open_port(
                        {spawn_executable, Path},
                        [{args, [unicode:characters_to_list(A) || A <- Arguments]},
                         {cd, unicode:characters_to_list(Directory)},
                         {env, [{unicode:characters_to_list(Name), unicode:characters_to_list(Value)}
                                || {Name, Value} <- Environment]},
                         exit_status, stderr_to_stdout, binary, hide, use_stdio,
                         {line, 65536}]
                    ) of
                        Port -> resident_ready(Key, Port)
                    catch
                        error:_ ->
                            put(Key, unavailable),
                            error
                    end
            end
    end.

resident_ready(Key, Port) ->
    OsPid = case erlang:port_info(Port, os_pid) of
        {os_pid, Pid} -> Pid;
        undefined -> undefined
    end,
    Deadline = erlang:monotonic_time(millisecond) + ?RESIDENT_START,
    case resident_reply(Port, <<"ready">>, Deadline) of
        {reply, [<<"clean">>]} ->
            put(Key, {Port, OsPid}),
            {ok, Port, OsPid};
        ended ->
            resident_end(Key, Port, undefined),
            put(Key, unavailable),
            error;
        _ ->
            resident_end(Key, Port, OsPid),
            put(Key, unavailable),
            error
    end.

%% The fields after Id on the line that the resident runtime writes for it,
%% `ended` when the runtime ends first and `timeout` at Deadline, a reading
%% of the clock in milliseconds. Everything else the runtime and its tests
%% print is thrown away. The clock is read before every line, since a
%% runtime that keeps printing would always have one waiting. Exported for
%% its test.
resident_reply(Port, Id, Deadline) ->
    Prefix = <<"metamon-resident ", Id/binary, " ">>,
    Size = byte_size(Prefix),
    case Deadline - erlang:monotonic_time(millisecond) of
        Left when Left =< 0 ->
            timeout;
        Left ->
            receive
                {Port, {data, {eol, <<Prefix:Size/binary, Rest/binary>>}}} ->
                    {reply, binary:split(Rest, <<" ">>, [global, trim_all])};
                {Port, {data, _}} ->
                    resident_reply(Port, Id, Deadline);
                {Port, {exit_status, _}} ->
                    ended
            after Left ->
                timeout
            end
    end.

%% Forget the resident runtime under Key and close its port, which makes it
%% halt. With OsPid it is killed first, in case a test keeps it from halting.
resident_end(Key, Port, OsPid) ->
    erase(Key),
    case {OsPid, os:find_executable("kill")} of
        {undefined, _} -> ok;
        {_, false} -> ok;
        {_, Kill} ->
            Killer = open_port({spawn_executable, Kill},
                               [{args, ["-9", integer_to_list(OsPid)]},
                                exit_status, stderr_to_stdout, hide]),
            receive {Killer, {exit_status, _}} -> ok end,
            flush_port(Killer)
    end,
    try port_close(Port) catch error:badarg -> true end,
    flush_port(Port).

flush_port(Port) ->
    receive {Port, _} -> flush_port(Port) after 0 -> ok end.

%% Run Executable with Arguments in the current directory, writing to the
%% standard output and error of this process as it goes, and return
%% {ok, Status}, or {error, nil} when it is not on PATH.
run_inheriting(Executable, Arguments) ->
    case os:find_executable(unicode:characters_to_list(Executable)) of
        false ->
            {error, nil};
        Path ->
            Port = open_port(
                {spawn_executable, Path},
                [{args, [unicode:characters_to_list(A) || A <- Arguments]},
                 %% No mutant is active in a build or in a coverage run,
                 %% whatever the process that started this one had set.
                 {env, [{"METAMON_SCHEMA_ACTIVE", "0"}]},
                 exit_status, nouse_stdio, hide]
            ),
            receive {Port, {exit_status, Status}} -> {ok, Status} end
    end.

%% Run by `gleam run -m metamon/mutation -- coverage` in a fresh `erl`, so
%% that a test cannot stop the command and the modules of the command are not
%% replaced while it runs. The plain arguments are the file to write, the
%% package, the modules to measure, `--` and the test modules. The package's
%% applications are started as `gleam test` does. Each line of the file is
%% "module<TAB>line<TAB>calls". Halts with 0 when every test passes, 1 when
%% one fails and 2 when the measuring itself fails.
measure_coverage() ->
    try
        io:setopts(standard_io, [binary, {encoding, utf8}]),
        io:setopts(standard_error, [{encoding, utf8}]),
        [Output, Package | Rest] = init:get_plain_arguments(),
        {Measured, ["--" | Tests]} = lists:splitwith(fun(A) -> A =/= "--" end, Rest),
        cover:start(),
        Compiled = [{N, cover:compile_beam(list_to_atom(N))} || N <- Measured],
        Modules = [M || {_, {ok, M}} <- Compiled],
        [io:format(standard_error, "cover cannot measure ~s: ~p~n", [N, E])
         || {N, {error, E}} <- Compiled],
        case {Measured, Modules} of
            {[_ | _], []} -> erlang:error(no_module_measured);
            _ -> ok
        end,
        {ok, _} = application:ensure_all_started(list_to_atom(Package)),
        %% gleeunit scales eunit's 5 s timeout by 10. Code measured by cover
        %% runs several times slower, and a test with a tight loop (packkit's
        %% 7z key derivation) passed `gleam test` but ran past 50 s here, so
        %% the scale is ten times larger.
        Result = eunit:test([list_to_atom(T) || T <- Tests], [{scale_timeouts, 100}]),
        Lines = [io_lib:format("~s\t~B\t~B~n", [M, Line, Calls])
                 || M <- Modules,
                    {ok, Counts} <- [cover:analyse(M, calls, line)],
                    {{_, Line}, Calls} <- Counts,
                    Line > 0],
        ok = file:write_file(Output, Lines),
        halt(case Result of ok -> 0; _ -> 1 end)
    catch
        Class:Reason:Stacktrace ->
            io:format(standard_error, "~p~n", [{Class, Reason, Stacktrace}]),
            halt(2)
    end.

%% Progress of a mutation run as one mark per mutant, wrapped at the width of
%% the terminal. Workers print from processes of their own, so the column is
%% a counter they all update.
progress_start() ->
    Terminal = case io:getopts(standard_io) of
        Options when is_list(Options) ->
            proplists:get_value(terminal, Options, false);
        _ -> false
    end,
    Width = case io:columns() of
        {ok, Columns} when Columns >= 20 -> Columns;
        _ -> 80
    end,
    Color = os:getenv("NO_COLOR", "") =:= "",
    persistent_term:put(metamon_progress, {Width, Color, atomics:new(1, [])}),
    Terminal =:= true.

progress_mark(Mark, Color) ->
    {Width, Colored, Column} = persistent_term:get(metamon_progress),
    Painted = case {Colored, Color} of
        {true, <<_, _/binary>>} -> [<<"\e[">>, Color, <<"m">>, Mark, <<"\e[0m">>];
        _ -> Mark
    end,
    Text = case atomics:add_get(Column, 1, 1) rem Width of
        0 -> [Painted, <<"\n">>];
        _ -> Painted
    end,
    io:put_chars(Text),
    nil.

progress_end() ->
    {Width, _, Column} = persistent_term:get(metamon_progress),
    case atomics:get(Column, 1) rem Width of
        0 -> ok;
        _ -> io:put_chars(<<"\n">>)
    end,
    nil.
