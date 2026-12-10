(**************************************************************************)
(*                                                                        *)
(*                                 OCaml                                  *)
(*                                                                        *)
(*   All rights reserved.  This file is distributed under the terms of    *)
(*   the GNU Lesser General Public License version 2.1, with the          *)
(*   special exception on linking described in the file LICENSE.          *)
(*                                                                        *)
(**************************************************************************)

(* Benchmarks of OxCaml language features. *)

type point =
  { px : int;
    py : int
  }

let[@inline never] dot_local (p @ local) (q @ local) =
  (p.px * q.px) + (p.py * q.py)

let[@inline never] dot_global p q = (p.px * q.px) + (p.py * q.py)

let sum_stack n =
  let acc = ref 0 in
  for i = 1 to n do
    let p = stack_ { px = i; py = i + 1 } in
    let q = stack_ { px = i + 2; py = i + 3 } in
    acc := !acc + dot_local p q
  done;
  !acc

let sum_heap n =
  let acc = ref 0 in
  for i = 1 to n do
    let p = { px = i; py = i + 1 } in
    let q = { px = i + 2; py = i + 3 } in
    acc := !acc + dot_global p q
  done;
  !acc

let benchmarks =
  let open Codspeed in
  [ group "allocation"
      [ bench "records_on_stack_1000000" (fun () -> sum_stack 1_000_000);
        bench "records_on_heap_1000000" (fun () -> sum_heap 1_000_000)
      ]
  ]

let () = Codspeed.main ~file:__FILE__ benchmarks
