# fresh_public: frozen ten-arm event-reference comparison

Independent V4 test.
Full performance below is event-reference evidence, separate from actual RTL and board observations.

| Method | Queue area | Departures | Final EW/NS | Peak EW/NS | Overflow |
| --- | ---: | ---: | --- | --- | ---: |
| legacy logic | 928812 | 56487 | 0/0 | 70/65 | 0 |
| V4 NN warm8 | 718858 | 56487 | 0/0 | 62/67 | 0 |
| new NN shared128 | 741490 | 56487 | 0/0 | 62/67 | 0 |
| current native1 | 835525 | 56487 | 0/0 | 59/60 | 0 |
| MA8 native8 | 739528 | 56487 | 0/0 | 72/58 | 0 |
| frozen V3 MPC128 | 740140 | 56487 | 0/0 | 58/63 | 0 |
| current shared128 | 853665 | 56487 | 0/0 | 62/65 | 0 |
| MA8 shared128 | 757046 | 56487 | 0/0 | 72/63 | 0 |
| strong noNN EMA8 | 740359 | 56487 | 0/0 | 72/58 | 0 |
| frozen V2 affine8 | 839947 | 56487 | 0/0 | 62/64 | 0 |

| V4 warm8 vs reference | Area improvement % | W/T/L | Departure difference |
| --- | ---: | --- | ---: |
| legacy logic | 22.605 | 82/0/14 | 0 |
| new NN shared128 | 3.052 | 73/0/23 | 0 |
| current native1 | 13.963 | 70/0/26 | 0 |
| MA8 native8 | 2.795 | 56/0/40 | 0 |
| frozen V3 MPC128 | 2.875 | 57/1/38 | 0 |
| current shared128 | 15.792 | 71/0/25 | 0 |
| MA8 shared128 | 5.044 | 64/0/32 | 0 |
| strong noNN EMA8 | 2.904 | 57/0/39 | 0 |
| frozen V2 affine8 | 14.416 | 72/0/24 | 0 |

## Groups

| Group | V4 area | vs current native1 % | vs MA8 native8 % | vs V3 % |
| --- | ---: | ---: | ---: | ---: |
| 2023-04-05 | 305036 | 15.102 | 2.985 | 3.832 |
| 2023-04-06 | 413822 | 13.105 | 2.654 | 2.158 |

All adverse case IDs, directional results, complete metrics and uncertainty definitions are retained in the companion JSON.
