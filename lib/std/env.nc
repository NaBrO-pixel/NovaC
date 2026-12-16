// std.env (F-523, D-090): the program's command-line arguments.
//
//     import std.env;
//     for (usize i = 0; i < env.args_len(); i++) { io.println("{}", env.arg(i).unwrap()); }
//
// Argument 0 is the program's name as it was run.
@mode(controlled) module std.env;
import core.ffi;
import std.sys;

public usize args_len() { return sys.arg_count(); }

// Argument i, or none when i >= args_len().
public optional<str<'static>> arg(usize i) {
    if (i >= sys.arg_count()) { return none; }
    unsafe { return some(ffi.to_str(sys.arg_at(i))); }
}
