% Synthetic fixture: the checker of slots.mzn.
int: n;
array[1..n] of int: start;
constraint forall(i in 1..n)(start[i] >= 0);
