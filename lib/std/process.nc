// std.process (F-507, D-087): ending the program, for hosted targets.
@mode(controlled) module std.process;

@link_name("exit") @noreturn extern "C" void c_exit(c_int status);
@link_name("abort") @noreturn extern "C" void c_abort();

// Ends the program with status code (0: success), after flushing the C
// library's buffered output. Destructors of live values do not run.
@noreturn public void exit(i32 code) { unsafe { c_exit(c_int(code)); } }

// Ends the program abnormally (SIGABRT), without flushing.
@noreturn public void abort() { unsafe { c_abort(); } }
