#!/usr/bin/env escript
%%! -noshell
%%
%% Verify that the Erlang/OTP crypto being used actually provides working
%% ML-KEM and ML-DSA support (the AWS-LC PQC build).
%%
-mode(compile).

main(_Args) ->
    try
        {ok, _} = application:ensure_all_started(crypto),
        check_aws_lc(),
        check_supported_algorithms(),
        lists:foreach(fun check_kem/1, [mlkem512, mlkem768, mlkem1024]),
        lists:foreach(fun check_mldsa/1, [mldsa44, mldsa65, mldsa87]),
        io:format("PQC tests passed: ML-KEM and ML-DSA operations work~n"),
        halt(0)
    catch
        Class:Reason:Stack ->
            io:format(standard_error, "PQC test failed: ~p:~p~n~p~n", [Class, Reason, Stack]),
            halt(1)
    end.

check_aws_lc() ->
    [{_, _, VersionString} | _] = crypto:info_lib(),
    case binary:match(VersionString, <<"AWS-LC">>) of
        nomatch -> error({crypto_is_not_linked_against_aws_lc, VersionString});
        _ -> ok
    end.

check_supported_algorithms() ->
    Kems = crypto:supports(kems),
    [true = lists:member(Alg, Kems) || Alg <- [mlkem512, mlkem768, mlkem1024]],
    Pks = crypto:supports(public_keys),
    [true = lists:member(Alg, Pks) || Alg <- [mldsa44, mldsa65, mldsa87]],
    ok.

check_kem(Alg) ->
    {PubSize, PrivSize, EncapSize} = kem_sizes(Alg),
    {Pub, Priv} = crypto:generate_key(Alg, []),
    {Pub, Priv} = crypto:generate_key(Alg, [], Priv),
    PubSize = byte_size(Pub),
    PrivSize = byte_size(Priv),
    {Secret, Encap} = crypto:encapsulate_key(Alg, Pub),
    EncapSize = byte_size(Encap),
    32 = byte_size(Secret),
    Secret = crypto:decapsulate_key(Alg, Priv, Encap),
    %% ML-KEM rejects a corrupt ciphertext implicitly, not with an error.
    <<EncapByte, EncapRest/binary>> = Encap,
    BadEncap = <<(EncapByte bxor 1), EncapRest/binary>>,
    BadSecret = crypto:decapsulate_key(Alg, Priv, BadEncap),
    true = is_binary(BadSecret),
    32 = byte_size(BadSecret),
    true = BadSecret =/= Secret,
    BadSecret = crypto:decapsulate_key(Alg, Priv, BadEncap),
    <<PrivByte, PrivRest/binary>> = Priv,
    BadPriv = <<(PrivByte bxor 1), PrivRest/binary>>,
    expect_error(fun() -> crypto:generate_key(Alg, [], BadPriv) end),
    expect_error(fun() -> crypto:decapsulate_key(Alg, BadPriv, Encap) end),
    expect_error(fun() -> crypto:decapsulate_key(Alg, Priv, binary:part(Encap, 0, EncapSize - 1)) end),
    expect_error(fun() -> crypto:decapsulate_key(Alg, Priv, <<Encap/binary, 0>>) end),
    expect_error(fun() -> crypto:generate_key(Alg, [], <<>>) end),
    expect_error(fun() -> crypto:encapsulate_key(Alg, <<>>) end),
    io:format("ML-KEM ~p: ok~n", [Alg]).

check_mldsa(Alg) ->
    {PubSize, PrivSize, SigSize} = mldsa_sizes(Alg),
    {Pub, Priv} = crypto:generate_key(Alg, []),
    {Pub, Priv} = crypto:generate_key(Alg, [], Priv),
    PubSize = byte_size(Pub),
    PrivSize = byte_size(Priv),
    Msg = <<"pqc test">>,
    [begin
         Sig = crypto:sign(Alg, Hash, Msg, {expandedkey, Priv}),
         SigSize = byte_size(Sig),
         true = crypto:verify(Alg, Hash, Msg, Sig, Pub)
     end || Hash <- [none, sha]],
    RawSig = crypto:sign(Alg, none, Msg, Priv),
    SigSize = byte_size(RawSig),
    true = crypto:verify(Alg, none, Msg, RawSig, Pub),
    <<RawByte, RawRest/binary>> = RawSig,
    BadRaw = <<(RawByte bxor 1), RawRest/binary>>,
    false = crypto:verify(Alg, none, Msg, BadRaw, Pub),
    false = crypto:verify(Alg, none, <<"other">>, RawSig, Pub),
    false = crypto:verify(Alg, none, Msg, binary:part(RawSig, 0, SigSize - 1), Pub),
    %% Seed and expanded key handling.
    Seed = crypto:strong_rand_bytes(32),
    {SeedPub, SeedPriv} = crypto:generate_key(Alg, [], {seed, Seed}),
    PubSize = byte_size(SeedPub),
    PrivSize = byte_size(SeedPriv),
    {SeedPub, SeedPriv} = crypto:generate_key(Alg, [], Seed),
    {SeedPub, SeedPriv} = crypto:generate_key(Alg, [], SeedPriv),
    SeedSig = crypto:sign(Alg, none, Msg, {seed, Seed}),
    true = crypto:verify(Alg, none, Msg, SeedSig, SeedPub),
    SeedSig2 = crypto:sign(Alg, none, Msg, SeedPriv),
    true = crypto:verify(Alg, none, Msg, SeedSig2, SeedPub),
    expect_error(fun() -> crypto:sign(Alg, none, Msg, {seed, Priv}) end),
    expect_error(fun() -> crypto:sign(Alg, none, Msg, {expandedkey, Seed}) end),
    expect_error(fun() -> crypto:sign(Alg, none, Msg, Seed) end),
    expect_error(fun() -> crypto:sign(Alg, none, Msg, {seed, binary:part(Seed, 0, 31)}) end),
    expect_error(fun() -> crypto:sign(Alg, none, Msg, {seed, <<Seed/binary, 0>>}) end),
    expect_error(fun() -> crypto:generate_key(Alg, [], binary:part(Seed, 0, 31)) end),
    expect_error(fun() -> crypto:generate_key(Alg, [], <<Seed/binary, 0>>) end),
    %% context_string.
    Ctx = <<"ctx">>,
    C = fun(Bin) -> [{context_string, Bin}] end,
    SigCtx = crypto:sign(Alg, none, Msg, Priv, C(Ctx)),
    true = crypto:verify(Alg, none, Msg, SigCtx, Pub, C(Ctx)),
    false = crypto:verify(Alg, none, Msg, SigCtx, Pub, []),
    false = crypto:verify(Alg, none, Msg, SigCtx, Pub, C(<<>>)),
    false = crypto:verify(Alg, none, Msg, SigCtx, Pub, C(<<"Ctx">>)),
    false = crypto:verify(Alg, none, Msg, SigCtx, Pub, C(<<"ctX">>)),
    false = crypto:verify(Alg, none, Msg, SigCtx, Pub, C(<<"ct">>)),
    false = crypto:verify(Alg, none, Msg, SigCtx, Pub, C(<<"ctx", 0>>)),
    SigNone = crypto:sign(Alg, none, Msg, Priv, []),
    true = crypto:verify(Alg, none, Msg, SigNone, Pub, []),
    true = crypto:verify(Alg, none, Msg, SigNone, Pub, C(<<>>)),
    false = crypto:verify(Alg, none, Msg, SigNone, Pub, C(Ctx)),
    SigEmpty = crypto:sign(Alg, none, Msg, Priv, C(<<>>)),
    true = crypto:verify(Alg, none, Msg, SigEmpty, Pub, []),
    false = crypto:verify(Alg, none, Msg, SigEmpty, Pub, C(Ctx)),
    Max = crypto:strong_rand_bytes(255),
    MaxSig = crypto:sign(Alg, none, Msg, Priv, C(Max)),
    true = crypto:verify(Alg, none, Msg, MaxSig, Pub, C(Max)),
    TooLong = crypto:strong_rand_bytes(256),
    expect_error(fun() -> crypto:sign(Alg, none, Msg, Priv, C(TooLong)) end),
    expect_error(fun() -> crypto:sign(Alg, none, Msg, Priv, C(foobar)) end),
    io:format("ML-DSA ~p: ok~n", [Alg]).

expect_error(Fun) ->
    try Fun() of
        Result -> error({expected_error, Result})
    catch
        error:{Tag, _, _} when Tag =:= badarg; Tag =:= error -> ok;
        error:Reason -> error({unexpected_error, Reason})
    end.

kem_sizes(mlkem512) -> {800, 1632, 768};
kem_sizes(mlkem768) -> {1184, 2400, 1088};
kem_sizes(mlkem1024) -> {1568, 3168, 1568}.

mldsa_sizes(mldsa44) -> {1312, 2560, 2420};
mldsa_sizes(mldsa65) -> {1952, 4032, 3309};
mldsa_sizes(mldsa87) -> {2592, 4896, 4627}.
