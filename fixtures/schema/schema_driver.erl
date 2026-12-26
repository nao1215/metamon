-module(schema_driver).

%% Compares the mutants built into `fixture_schema` with the same mutants
%% applied one at a time, for test/schema_test.gleam. `fixture` is the module
%% without a mutant and `variant_N` the module with mutant N applied.

-export([main/0, note/2]).

%% Called by the fixture: records Label in the process of the probe.
note(Label, Value) ->
    put(schema_notes, [Label | notes()]),
    Value.

notes() ->
    case get(schema_notes) of
        undefined -> [];
        Notes -> Notes
    end.

%% Plain arguments: "all", the number of mutants and the numbers of those
%% built in, or "one" and a number that the environment made active. Prints
%% one line per finding:
%%
%% differs N    the built-in mutant N does not act like `variant_N`
%% leaks N      a mutant that is not built in changes the module
%% unnoticed N  no probe tells `variant_N` from `fixture`
%% unmutated    the module with no active mutant does not act like `fixture`
main() ->
    case init:get_plain_arguments() of
        ["all", Count | Embedded] ->
            all(list_to_integer(Count), [list_to_integer(N) || N <- Embedded]);
        ["one", Number] ->
            N = list_to_integer(Number),
            report("differs", N, run(fixture_schema) =:= run(variant(N)))
    end,
    halt(0).

all(Count, Embedded) ->
    Original = run(fixture),
    report("unmutated", 0, Original =:= active(0)),
    lists:foreach(
        fun(N) ->
            Variant = run(variant(N)),
            Schema = active(N),
            case lists:member(N, Embedded) of
                true ->
                    report("differs", N, Schema =:= Variant),
                    report("unnoticed", N, Variant =/= Original);
                false ->
                    report("leaks", N, Schema =:= Original)
            end
        end,
        lists:seq(1, Count)).

report(_, _, true) -> ok;
report(Finding, N, false) -> io:format("~s ~B~n", [Finding, N]).

variant(N) ->
    list_to_atom("variant_" ++ integer_to_list(N)).

%% What `fixture_schema` gives with mutant N active.
active(N) ->
    persistent_term:put(metamon_schema_active, N),
    run(fixture_schema).

run(Module) ->
    [outcome(Probe) || Probe <- Module:probes()].

%% The value or the error of one probe and what it noted, from a process of
%% its own that is stopped after two seconds.
outcome(Probe) ->
    Parent = self(),
    {Pid, Ref} = spawn_monitor(fun() ->
        Result = try {ok, Probe()}
                 catch Class:Reason -> {Class, strip(Reason)}
                 end,
        Parent ! {self(), Result, notes()}
    end),
    receive
        {Pid, Result, Notes} ->
            erlang:demonitor(Ref, [flush]),
            {Result, Notes};
        {'DOWN', Ref, process, Pid, Reason} ->
            {down, Reason}
    after 2000 ->
        erlang:demonitor(Ref, [flush]),
        exit(Pid, kill),
        timeout
    end.

%% An error of Gleam names its module and byte offsets in the source, which
%% differ between the modules compared. The function and the line stay.
strip(Map) when is_map(Map) ->
    maps:map(
        fun(_, Value) -> strip(Value) end,
        maps:without([module, file, start, 'end', expression_start,
                      pattern_start, pattern_end], Map));
strip(List) when is_list(List) ->
    [strip(Item) || Item <- List];
strip(Other) ->
    Other.
