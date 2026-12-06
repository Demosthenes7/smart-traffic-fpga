# seen_v3_public: frozen ten-arm event-reference comparison

Seen V3 regression; not independent V4 performance.
Full performance below is event-reference evidence, separate from actual RTL and board observations.

| Method | Queue area | Departures | Final EW/NS | Peak EW/NS | Overflow |
| --- | ---: | ---: | --- | --- | ---: |
| legacy logic | 4179169 | 62168 | 2504/0 | 2140/198 | 2448 |
| V4 NN warm8 | 3580538 | 62473 | 2199/0 | 2001/204 | 2162 |
| new NN shared128 | 3695546 | 62458 | 2214/0 | 2012/202 | 2187 |
| current native1 | 3823122 | 62435 | 2237/0 | 1986/207 | 2156 |
| MA8 native8 | 3587451 | 62469 | 2203/0 | 1999/196 | 2160 |
| frozen V3 MPC128 | 3688753 | 62458 | 2214/0 | 2012/200 | 2187 |
| current shared128 | 3841644 | 62462 | 2210/0 | 2004/215 | 2188 |
| MA8 shared128 | 3692563 | 62460 | 2212/0 | 2010/191 | 2188 |
| strong noNN EMA8 | 3613941 | 62464 | 2208/0 | 1999/196 | 2166 |
| frozen V2 affine8 | 4033242 | 62406 | 2263/3 | 1994/188 | 2185 |

| V4 warm8 vs reference | Area improvement % | W/T/L | Departure difference |
| --- | ---: | --- | ---: |
| legacy logic | 14.324 | 52/0/8 | 305 |
| new NN shared128 | 3.112 | 46/0/14 | 15 |
| current native1 | 6.345 | 44/0/16 | 38 |
| MA8 native8 | 0.193 | 32/1/27 | 4 |
| frozen V3 MPC128 | 2.934 | 35/0/25 | 15 |
| current shared128 | 6.797 | 47/0/13 | 11 |
| MA8 shared128 | 3.034 | 41/0/19 | 13 |
| strong noNN EMA8 | 0.924 | 30/0/30 | 9 |
| frozen V2 affine8 | 11.224 | 46/0/14 | 67 |

## Groups

| Group | V4 area | vs current native1 % | vs MA8 native8 % | vs V3 % |
| --- | ---: | ---: | ---: | ---: |
| Hangzhou | 2505508 | 4.366 | 0.602 | 3.257 |
| Jinan | 636865 | 9.736 | -1.133 | 2.429 |
| Xday4 | 438165 | 11.958 | -0.260 | 1.797 |

All adverse case IDs, directional results, complete metrics and uncertainty definitions are retained in the companion JSON.
