(**************************************************************************)
(*                                                                        *)
(*                                 OCaml                                  *)
(*                                                                        *)
(*   All rights reserved.  This file is distributed under the terms of    *)
(*   the GNU Lesser General Public License version 2.1, with the          *)
(*   special exception on linking described in the file LICENSE.          *)
(*                                                                        *)
(**************************************************************************)

let integration_name = "codspeed-ocaml"

let integration_version = "0.1.0"

module Hooks = struct
  external init : unit -> bool = "caml_codspeed_init"

  external deinit : unit -> unit = "caml_codspeed_deinit"

  external is_instrumented : unit -> bool = "caml_codspeed_is_instrumented"

  external set_integration : string -> string -> int
    = "caml_codspeed_set_integration"

  external set_environment : string -> string -> string -> int
    = "caml_codspeed_set_environment"

  external write_environment : unit -> int
    = "caml_codspeed_write_environment"

  external start_benchmark : unit -> int = "caml_codspeed_start_benchmark"

  external stop_benchmark : unit -> int = "caml_codspeed_stop_benchmark"

  external set_executed_benchmark : string -> int
    = "caml_codspeed_set_executed_benchmark"

  external add_benchmark_markers : int64 -> int64 -> int
    = "caml_codspeed_add_benchmark_markers"

  external current_timestamp : unit -> (int64[@unboxed])
    = "caml_codspeed_current_timestamp_byte" "caml_codspeed_current_timestamp"
    [@@noalloc]

  (* Runs the function below the [__codspeed_root_frame__] frame. *)
  external run : (unit -> unit) -> unit = "caml_codspeed_run"

  external measure_once : (unit -> unit) -> unit = "caml_codspeed_measure_once"

  external getpid : unit -> int = "caml_codspeed_getpid"
end

type t =
  | Bench of
      { name : string;
        prepare : unit -> unit -> unit
      }
  | Group of string * t list

let bench name f =
  let prepare () () = ignore (Sys.opaque_identity (f ())) in
  Bench { name; prepare }

let bench_with_setup name ~setup f =
  let prepare () =
    let input = setup () in
    fun () -> ignore (Sys.opaque_identity (f input))
  in
  Bench { name; prepare }

let group name benchmarks = Group (name, benchmarks)

type mode =
  | Check  (** Not run by CodSpeed: run each benchmark once. *)
  | Single_run  (** CPU simulation, and modes which measure a single run. *)
  | Walltime

type benchmark =
  { uri : string;
    name : string;
    prepare : unit -> unit -> unit
  }

let rec flatten ~prefix acc = function
  | Bench { name; prepare } ->
    { uri = prefix ^ "::" ^ name; name; prepare } :: acc
  | Group (name, benchmarks) ->
    List.fold_left (flatten ~prefix:(prefix ^ "::" ^ name)) acc benchmarks

let check what status =
  if status <> 0
  then Printf.ksprintf failwith "codspeed: failed to %s (error %d)" what status

(* Path handling, to identify benchmarks by their file in the repository *)

let normalize_path path =
  let rec go acc = function
    | [] -> List.rev acc
    | ("" | ".") :: rest -> go acc rest
    | ".." :: rest -> (
      match acc with [] -> go acc rest | _ :: acc -> go acc rest)
    | part :: rest -> go (part :: acc) rest
  in
  go [] (String.split_on_char '/' path)

let rec find_repository_root dir =
  if Sys.file_exists (Filename.concat dir ".git")
  then Some dir
  else
    let parent = Filename.dirname dir in
    if String.equal parent dir then None else find_repository_root parent

(* Relative paths are relative to the root of the repository, as in the
   [__FILE__] of a file compiled by dune. *)
let repository_relative_path file =
  if Filename.is_relative file
  then String.concat "/" (normalize_path file)
  else
    let parts = normalize_path file in
    match find_repository_root (Filename.dirname file) with
    | None -> file
    | Some root ->
      let rec drop root_parts parts =
        match root_parts, parts with
        | [], parts -> String.concat "/" parts
        | r :: root_parts, p :: parts when String.equal r p ->
          drop root_parts parts
        | _ -> file
      in
      drop (normalize_path root) parts

(* Walltime measurement *)

let warmup_time_ns = 1_000_000_000L

let max_time_ns = 3_000_000_000L

let min_round_time_ns = 1_000_000L

let max_rounds = 10_000

let elapsed_ns start = Int64.sub (Hooks.current_timestamp ()) start

let repeat f iterations () =
  for _ = 1 to iterations do
    f ()
  done

(* Runs [f] with an increasing number of iterations until the warmup time is
   over, and returns an estimate of the time of an iteration, in ns. *)
let warmup f =
  let start = Hooks.current_timestamp () in
  let rec loop iterations =
    let round_start = Hooks.current_timestamp () in
    Hooks.run (repeat f iterations);
    let round_time = elapsed_ns round_start in
    if Int64.compare (elapsed_ns start) warmup_time_ns >= 0
    then Int64.to_float round_time /. float_of_int iterations
    else loop (iterations * 2)
  in
  loop 1

type stats =
  { min_ns : float;
    max_ns : float;
    mean_ns : float;
    stdev_ns : float;
    q1_ns : float;
    median_ns : float;
    q3_ns : float;
    rounds : int;
    total_time : float;
    iqr_outlier_rounds : int;
    stdev_outlier_rounds : int;
    iter_per_round : int
  }

let quantile sorted q =
  let n = Array.length sorted in
  let pos = q *. float_of_int (n - 1) in
  let k = int_of_float pos in
  if k + 1 < n
  then
    sorted.(k) +. ((pos -. float_of_int k) *. (sorted.(k + 1) -. sorted.(k)))
  else sorted.(k)

let count p times =
  Array.fold_left (fun n x -> if p x then n + 1 else n) 0 times

let compute_stats ~iter_per_round round_times_ns =
  let total_ns = Array.fold_left ( +. ) 0. round_times_ns in
  let times =
    Array.map (fun t -> t /. float_of_int iter_per_round) round_times_ns
  in
  let rounds = Array.length times in
  let mean_ns = Array.fold_left ( +. ) 0. times /. float_of_int rounds in
  let variance =
    Array.fold_left (fun acc t -> acc +. ((t -. mean_ns) ** 2.)) 0. times
    /. float_of_int rounds
  in
  let stdev_ns = sqrt variance in
  let sorted = Array.copy times in
  Array.sort Float.compare sorted;
  let q1_ns = quantile sorted 0.25 and q3_ns = quantile sorted 0.75 in
  let iqr = q3_ns -. q1_ns in
  { min_ns = sorted.(0);
    max_ns = sorted.(rounds - 1);
    mean_ns;
    stdev_ns;
    q1_ns;
    median_ns = quantile sorted 0.5;
    q3_ns;
    rounds;
    total_time = total_ns /. 1e9;
    iqr_outlier_rounds =
      count
        (fun t -> t < q1_ns -. (1.5 *. iqr) || t > q3_ns +. (1.5 *. iqr))
        times;
    stdev_outlier_rounds =
      count
        (fun t ->
          t < mean_ns -. (3. *. stdev_ns) || t > mean_ns +. (3. *. stdev_ns))
        times;
    iter_per_round
  }

let measure_walltime ~instrumented f =
  let time_per_iteration_ns = Float.max 1. (warmup f) in
  let iter_per_round =
    Int64.to_float min_round_time_ns /. time_per_iteration_ns
    |> Float.ceil |> int_of_float |> max 1
  in
  let rounds =
    let round_time_ns = time_per_iteration_ns *. float_of_int iter_per_round in
    int_of_float (Int64.to_float max_time_ns /. round_time_ns)
    |> max 1 |> min max_rounds
  in
  let starts = Array.make rounds 0L and stops = Array.make rounds 0L in
  let round = repeat f iter_per_round in
  Gc.full_major ();
  if instrumented then check "start the benchmark" (Hooks.start_benchmark ());
  Fun.protect
    ~finally:(fun () -> if instrumented then ignore (Hooks.stop_benchmark ()))
    (fun () ->
      for i = 0 to rounds - 1 do
        starts.(i) <- Hooks.current_timestamp ();
        Hooks.run round;
        stops.(i) <- Hooks.current_timestamp ()
      done);
  if instrumented
  then
    for i = 0 to rounds - 1 do
      check "add the benchmark markers"
        (Hooks.add_benchmark_markers starts.(i) stops.(i))
    done;
  Array.init rounds (fun i -> Int64.to_float (Int64.sub stops.(i) starts.(i)))
  |> compute_stats ~iter_per_round

(* Walltime results, read by the CodSpeed runner *)

let json_string s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter
    (function
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | c when Char.code c < 0x20 ->
        Buffer.add_string b (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char b c)
    s;
  Buffer.add_char b '"';
  Buffer.contents b

let json_float f = if Float.is_finite f then Printf.sprintf "%.17g" f else "0"

let write_walltime_results results =
  let directory =
    Filename.concat
      (Option.value (Sys.getenv_opt "CODSPEED_PROFILE_FOLDER") ~default:".")
      "results"
  in
  (try Sys.mkdir directory 0o755 with Sys_error _ -> ());
  let pid = Hooks.getpid () in
  let file = Filename.concat directory (Printf.sprintf "%d.json" pid) in
  let benchmark ({ name; uri; _ }, s) =
    Printf.sprintf
      {|    {
      "name": %s,
      "uri": %s,
      "config": {
        "warmup_time_ns": %Ld,
        "min_round_time_ns": %Ld,
        "max_time_ns": %Ld,
        "max_rounds": %d
      },
      "stats": {
        "min_ns": %s,
        "max_ns": %s,
        "mean_ns": %s,
        "stdev_ns": %s,
        "q1_ns": %s,
        "median_ns": %s,
        "q3_ns": %s,
        "rounds": %d,
        "total_time": %s,
        "iqr_outlier_rounds": %d,
        "stdev_outlier_rounds": %d,
        "iter_per_round": %d,
        "warmup_iters": 0
      }
    }|}
      (json_string name) (json_string uri) warmup_time_ns min_round_time_ns
      max_time_ns max_rounds (json_float s.min_ns) (json_float s.max_ns)
      (json_float s.mean_ns) (json_float s.stdev_ns) (json_float s.q1_ns)
      (json_float s.median_ns) (json_float s.q3_ns) s.rounds
      (json_float s.total_time) s.iqr_outlier_rounds s.stdev_outlier_rounds
      s.iter_per_round
  in
  let oc = open_out file in
  Printf.fprintf oc
    {|{
  "creator": {
    "name": %s,
    "version": %s,
    "pid": %d
  },
  "instrument": {
    "type": "walltime"
  },
  "benchmarks": [
%s
  ]
}
|}
    (json_string integration_name)
    (json_string integration_version)
    pid
    (String.concat ",\n" (List.map benchmark results));
  close_out oc;
  Printf.printf "Walltime results written to %s\n%!" file

(* Driver *)

let pp_time ns =
  if ns < 1e3
  then Printf.sprintf "%.1f ns" ns
  else if ns < 1e6
  then Printf.sprintf "%.2f us" (ns /. 1e3)
  else if ns < 1e9
  then Printf.sprintf "%.2f ms" (ns /. 1e6)
  else Printf.sprintf "%.2f s" (ns /. 1e9)

let run_benchmark ~mode ~instrumented { uri; prepare; _ } =
  let f = prepare () in
  match mode with
  | Check ->
    Hooks.run f;
    Printf.printf "Checked: %s\n%!" uri;
    None
  | Single_run ->
    (* A first run outside of the measurement initializes lazy values and
       caches. *)
    Hooks.run f;
    Gc.full_major ();
    Hooks.measure_once f;
    check "report the benchmark" (Hooks.set_executed_benchmark uri);
    Printf.printf "Measured: %s\n%!" uri;
    None
  | Walltime ->
    let stats = measure_walltime ~instrumented f in
    if instrumented
    then check "report the benchmark" (Hooks.set_executed_benchmark uri);
    Printf.printf "Measured: %s (median %s, %d rounds of %d iterations)\n%!"
      uri (pp_time stats.median_ns) stats.rounds stats.iter_per_round;
    Some stats

let selected filters { uri; _ } =
  let contains s sub =
    let n = String.length s and m = String.length sub in
    let rec at i =
      i + m <= n && (String.equal (String.sub s i m) sub || at (i + 1))
    in
    at 0
  in
  match filters with
  | [] -> true
  | filters -> List.exists (contains uri) filters

let run benchmarks =
  if not (Hooks.init ()) then failwith "codspeed: failed to initialize";
  let instrumented = Hooks.is_instrumented () in
  let mode =
    match Sys.getenv_opt "CODSPEED_RUNNER_MODE" with
    | Some "walltime" -> Walltime
    | _ -> if instrumented then Single_run else Check
  in
  if instrumented
  then begin
    check "register the integration"
      (Hooks.set_integration integration_name integration_version);
    ignore (Hooks.set_environment "ocaml" "version" Sys.ocaml_version);
    ignore (Hooks.write_environment ())
  end;
  let results =
    List.filter_map
      (fun b ->
        Option.map (fun s -> b, s) (run_benchmark ~mode ~instrumented b))
      benchmarks
  in
  if mode = Walltime then write_walltime_results results;
  Hooks.deinit ()

let main ~file benchmarks =
  let prefix = repository_relative_path file in
  let list, filters =
    match List.tl (Array.to_list Sys.argv) with
    | "--list" :: filters -> true, filters
    | filters -> false, filters
  in
  let benchmarks =
    List.fold_left (flatten ~prefix) [] benchmarks
    |> List.rev
    |> List.filter (selected filters)
  in
  if list
  then List.iter (fun { uri; _ } -> print_endline uri) benchmarks
  else run benchmarks
