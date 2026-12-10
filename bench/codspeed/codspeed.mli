(**************************************************************************)
(*                                                                        *)
(*                                 OCaml                                  *)
(*                                                                        *)
(*   All rights reserved.  This file is distributed under the terms of    *)
(*   the GNU Lesser General Public License version 2.1, with the          *)
(*   special exception on linking described in the file LICENSE.          *)
(*                                                                        *)
(**************************************************************************)

(** A CodSpeed harness for OCaml benchmarks, built on the CodSpeed
    instrument-hooks library.

    The measurement depends on the [CODSPEED_RUNNER_MODE] environment
    variable, which the CodSpeed runner sets:
    - CPU simulation: each benchmark runs once, under Valgrind;
    - walltime: each benchmark runs for a few seconds, and the timings of
      its rounds are written to [$CODSPEED_PROFILE_FOLDER/results];
    - outside the runner, each benchmark runs once to check that it works.
      Setting [CODSPEED_RUNNER_MODE=walltime] runs the walltime loop
      locally and prints the timings. *)

type t

(** [bench name f] measures [f ()]. *)
val bench : string -> (unit -> 'a) -> t

(** [bench_with_setup name ~setup f] measures [f x], where [x] is the
    result of [setup ()]. [setup] runs once, outside of the measurement. *)
val bench_with_setup : string -> setup:(unit -> 'b) -> ('b -> 'a) -> t

(** [group name benchmarks] prefixes the names of [benchmarks] with
    [name]. *)
val group : string -> t list -> t

(** [main ~file benchmarks] runs [benchmarks]. Pass [__FILE__] as [file]:
    benchmarks are identified by the path of their file in the repository.
    A relative [file] is relative to the root of the repository, so compile
    the benchmarks from there (as dune does). The command-line arguments,
    if any, select the benchmarks whose name contains one of them. With
    [--list] as the first argument, the selected benchmarks are printed
    instead of run. *)
val main : file:string -> t list -> unit
