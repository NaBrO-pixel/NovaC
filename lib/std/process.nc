// std.process (F-507, D-087): ending the program, for hosted targets.
@mode(controlled) module std.process;
import std.sys;

// Ends the program with status code (0: success), after flushing the C
// library's buffered output. Destructors of live values do not run.
@noreturn public void exit(i32 code) { sys.exit_process(code); }

// Ends the program abnormally (SIGABRT), without flushing.
@noreturn public void abort() { sys.abort_process(); }
