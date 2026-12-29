---- MODULE cdp_transport_lifecycle_spec ----
\* Formal lifecycle model for cdp_transport session, delivery observer,
\* tracked outbound token, and re-entrant deinit semantics.
\* Extends the declaration module locked against Zig source types.
EXTENDS cdp_transport_lifecycle_model

CONSTANT supports_tracked

VARIABLES
    state,
    sessions,
    observer_set,
    observer_cleared_outside,
    observer_invoked_after_clear,
    accepted_tokens,
    pending_tokens,
    delivered_tokens,
    deferred_deinit,
    teardown_count

vars == <<
    state,
    sessions,
    observer_set,
    observer_cleared_outside,
    observer_invoked_after_clear,
    accepted_tokens,
    pending_tokens,
    delivered_tokens,
    deferred_deinit,
    teardown_count
>>

TypeOK ==
    /\ supports_tracked \in BOOLEAN
    /\ state \in States
    /\ sessions \in 0..max_sessions
    /\ observer_set \in BOOLEAN
    /\ observer_cleared_outside \in BOOLEAN
    /\ observer_invoked_after_clear \in BOOLEAN
    /\ accepted_tokens \in 0..max_tokens
    /\ pending_tokens \in 0..max_tokens
    /\ delivered_tokens \in 0..max_tokens
    /\ deferred_deinit \in BOOLEAN
    /\ teardown_count \in 0..1

Init ==
    /\ state = "stopped"
    /\ sessions = 0
    /\ observer_set = FALSE
    /\ observer_cleared_outside = FALSE
    /\ observer_invoked_after_clear = FALSE
    /\ accepted_tokens = 0
    /\ pending_tokens = 0
    /\ delivered_tokens = 0
    /\ deferred_deinit = FALSE
    /\ teardown_count = 0

StartTransport ==
    /\ state = "stopped"
    /\ state' = "running"
    /\ UNCHANGED <<
        sessions, observer_set, observer_cleared_outside,
        observer_invoked_after_clear, accepted_tokens, pending_tokens,
        delivered_tokens, deferred_deinit, teardown_count
        >>

OpenSession ==
    /\ state \in {"running", "in_callback"}
    /\ ~deferred_deinit
    /\ sessions < max_sessions
    /\ sessions' = sessions + 1
    /\ UNCHANGED <<
        state, observer_set, observer_cleared_outside,
        observer_invoked_after_clear, accepted_tokens, pending_tokens,
        delivered_tokens, deferred_deinit, teardown_count
        >>

RegisterObserver ==
    /\ state \in {"running", "in_callback"}
    /\ ~deferred_deinit
    /\ ~observer_set
    /\ observer_set' = TRUE
    /\ observer_cleared_outside' = FALSE
    /\ UNCHANGED <<
        state, sessions, observer_invoked_after_clear,
        accepted_tokens, pending_tokens, delivered_tokens,
        deferred_deinit, teardown_count
        >>

ClearObserver ==
    /\ state \in {"running", "in_callback"}
    /\ observer_set
    /\ observer_set' = FALSE
    /\ observer_cleared_outside' = IF state = "in_callback" THEN observer_cleared_outside ELSE TRUE
    /\ UNCHANGED <<
        state, sessions, observer_invoked_after_clear,
        accepted_tokens, pending_tokens, delivered_tokens,
        deferred_deinit, teardown_count
        >>

SendTracked ==
    /\ state \in {"running", "in_callback"}
    /\ ~deferred_deinit
    /\ supports_tracked
    /\ sessions > 0
    /\ accepted_tokens < max_tokens
    /\ accepted_tokens' = accepted_tokens + 1
    /\ pending_tokens' = pending_tokens + 1
    /\ UNCHANGED <<
        state, sessions, observer_set, observer_cleared_outside,
        observer_invoked_after_clear, delivered_tokens,
        deferred_deinit, teardown_count
        >>

EnterCallback ==
    /\ state = "running"
    /\ ~deferred_deinit
    /\ sessions > 0
    /\ state' = "in_callback"
    /\ UNCHANGED <<
        sessions, observer_set, observer_cleared_outside,
        observer_invoked_after_clear, accepted_tokens, pending_tokens,
        delivered_tokens, deferred_deinit, teardown_count
        >>

DeliverWire ==
    /\ state \in {"running", "in_callback"}
    /\ pending_tokens > 0
    /\ pending_tokens' = pending_tokens - 1
    /\ delivered_tokens' = delivered_tokens + 1
    /\ observer_invoked_after_clear' =
        IF observer_set /\ ~deferred_deinit /\ observer_cleared_outside
        THEN TRUE
        ELSE observer_invoked_after_clear
    /\ UNCHANGED <<
        state, sessions, observer_set, observer_cleared_outside,
        accepted_tokens, deferred_deinit, teardown_count
        >>

DeliverFail ==
    /\ state \in {"running", "in_callback"}
    /\ pending_tokens > 0
    /\ pending_tokens' = pending_tokens - 1
    /\ delivered_tokens' = delivered_tokens + 1
    /\ observer_invoked_after_clear' =
        IF observer_set /\ ~deferred_deinit /\ observer_cleared_outside
        THEN TRUE
        ELSE observer_invoked_after_clear
    /\ UNCHANGED <<
        state, sessions, observer_set, observer_cleared_outside,
        accepted_tokens, deferred_deinit, teardown_count
        >>

DropOnClose ==
    /\ state \in {"running", "in_callback", "shutting_down"}
    /\ pending_tokens > 0
    /\ pending_tokens' = pending_tokens - 1
    /\ delivered_tokens' = delivered_tokens + 1
    /\ observer_invoked_after_clear' =
        IF state # "shutting_down" /\ observer_set /\ ~deferred_deinit /\ observer_cleared_outside
        THEN TRUE
        ELSE observer_invoked_after_clear
    /\ UNCHANGED <<
        state, sessions, observer_set, observer_cleared_outside,
        accepted_tokens, deferred_deinit, teardown_count
        >>

CloseSession ==
    /\ state \in {"running", "in_callback", "shutting_down"}
    /\ sessions > 0
    /\ sessions' = sessions - 1
    /\ UNCHANGED <<
        state, observer_set, observer_cleared_outside,
        observer_invoked_after_clear, accepted_tokens, pending_tokens,
        delivered_tokens, deferred_deinit, teardown_count
        >>

RequestDeinit ==
    /\ state \in {"running", "in_callback"}
    /\ ~deferred_deinit
    /\ IF state = "in_callback"
       THEN /\ deferred_deinit' = TRUE
            /\ UNCHANGED state
       ELSE /\ state' = "shutting_down"
            /\ UNCHANGED deferred_deinit
    /\ UNCHANGED <<
        sessions, observer_set, observer_cleared_outside,
        observer_invoked_after_clear, accepted_tokens, pending_tokens,
        delivered_tokens, teardown_count
        >>

LeaveCallback ==
    /\ state = "in_callback"
    /\ state' = IF deferred_deinit THEN "shutting_down" ELSE "running"
    /\ deferred_deinit' = FALSE
    /\ UNCHANGED <<
        sessions, observer_set, observer_cleared_outside,
        observer_invoked_after_clear, accepted_tokens, pending_tokens,
        delivered_tokens, teardown_count
        >>

FinishTeardown ==
    /\ state = "shutting_down"
    /\ sessions = 0
    /\ pending_tokens = 0
    /\ teardown_count = 0
    /\ state' = "destroyed"
    /\ observer_set' = FALSE
    /\ teardown_count' = 1
    /\ UNCHANGED <<
        sessions, observer_cleared_outside, observer_invoked_after_clear,
        accepted_tokens, pending_tokens, delivered_tokens, deferred_deinit
        >>

Next ==
    \/ StartTransport
    \/ OpenSession
    \/ RegisterObserver
    \/ ClearObserver
    \/ SendTracked
    \/ EnterCallback
    \/ DeliverWire
    \/ DeliverFail
    \/ DropOnClose
    \/ CloseSession
    \/ RequestDeinit
    \/ LeaveCallback
    \/ FinishTeardown

Spec == Init /\ [][Next]_vars

\* At most one terminal delivery outcome per accepted nonzero token.
Inv_AtMostOneDeliveryOutcome ==
    /\ accepted_tokens = pending_tokens + delivered_tokens
    /\ delivered_tokens <= accepted_tokens

\* Nonzero tokens cannot be accepted when tracked delivery is unsupported.
Inv_TrackedUnsupportedRejectsTokens ==
    ~supports_tracked => accepted_tokens = 0

\* No observer callback runs after setDeliveryObserver(null) completes outside an observer.
Inv_NoObserverAfterClearOutside ==
    /\ ~observer_invoked_after_clear
    /\ observer_cleared_outside => ~observer_set

\* Teardown happens at most once and strictly matches destroyed state.
Inv_NoDoubleTeardown ==
    /\ teardown_count <= 1
    /\ (teardown_count = 1 <=> state = "destroyed")

\* Re-entrant deinit defers destruction strictly until the active callback returns.
Inv_DeferredDeinitOnlyInCallback ==
    deferred_deinit => (state = "in_callback" /\ teardown_count = 0)

====
