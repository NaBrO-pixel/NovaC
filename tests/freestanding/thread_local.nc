// @thread_local needs a hosted target (D-092): E7020 on a freestanding one.
@mode(kernel) module ftl;
@thread_local static u64 per_cpu = 0;
