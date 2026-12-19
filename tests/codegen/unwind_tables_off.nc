// Without -funwind-tables (the default, D-098): no uwtable attribute.
module uto;
i32 f(i32 x) { return x + 1; }
// CHECK: define internal i32 @_NC3utoM1f(i32 %0) #
// CHECK-NOT: uwtable
