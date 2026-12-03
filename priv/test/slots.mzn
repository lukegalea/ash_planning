% Synthetic fixture for the package's loop tests: place n slots.
int: n;
array[1..n] of var 0..95: start;
solve satisfy;
