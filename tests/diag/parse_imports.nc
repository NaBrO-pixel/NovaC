// Malformed imports.
import a.{};       // ERROR E2001
import a.b as ;    // ERROR E2001
import a.{f g};    // ERROR E2001
import ;           // ERROR E2001
i32 f() { return 0; }
import a.late;     // ERROR E2001
