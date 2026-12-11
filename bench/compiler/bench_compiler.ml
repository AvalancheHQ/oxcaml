(**************************************************************************)
(*                                                                        *)
(*                                 OCaml                                  *)
(*                                                                        *)
(*   All rights reserved.  This file is distributed under the terms of    *)
(*   the GNU Lesser General Public License version 2.1, with the          *)
(*   special exception on linking described in the file LICENSE.          *)
(*                                                                        *)
(**************************************************************************)

(* Benchmarks of the compiler, through compiler-libs.

   - [frontend]: parsing and type-checking of single programs.
   - [library]: builds of libraries vendored in the repository, compiling
     their modules in dependency order as a build system would: type-checking
     only, then the whole native pipeline (Flambda 2, the backend and the
     assembler) at several optimization levels. *)

let rec find_repository_root dir =
  if Sys.file_exists (Filename.concat dir ".git")
  then dir
  else
    let parent = Filename.dirname dir in
    if String.equal parent dir
    then failwith "bench_compiler: run it from the repository"
    else find_repository_root parent

let repository_root = find_repository_root (Sys.getcwd ())

let in_repository path = Filename.concat repository_root path

let read_file path =
  In_channel.with_open_bin path (fun ic -> In_channel.input_all ic)

let parse ~path source =
  let lexbuf = Lexing.from_string source in
  Location.init lexbuf path;
  Parse.implementation lexbuf

let parse_interface ~path source =
  let lexbuf = Lexing.from_string source in
  Location.init lexbuf path;
  Parse.interface lexbuf

let fail_with_error exn =
  let backtrace = Printexc.get_raw_backtrace () in
  (match Location.error_of_exn exn with
   | Some (`Ok report) -> Location.print_report Format.err_formatter report
   | Some `Already_displayed -> ()
   | None ->
     Printf.eprintf "Uncaught exception: %s\n%s%!" (Printexc.to_string exn)
       (Printexc.raw_backtrace_to_string backtrace));
  exit 2

let set_include_dirs dirs =
  Clflags.include_dirs
    := List.map (fun path -> { Clflags.path; cmx_guaranteed = false }) dirs

(* Single programs *)

type program =
  { path : string;
    include_dirs : string list;
    strict_sequence : bool
  }

let programs =
  [ (* Classic benchmark programs from the testsuite. *)
    "boyer", "testsuite/tests/misc/boyer.ml", [], false;
    "nucleic", "testsuite/tests/misc/nucleic.ml", [], false;
    "sorts", "testsuite/tests/misc/sorts.ml", [], false;
    (* The printf engine of the standard library, heavy on GADTs. *)
    "camlinternalFormat", "stdlib/camlinternalFormat.ml", [], false;
    (* The core of the OxCaml type checker, checked against its interface as
       when the compiler is built. *)
    "typecore", "typing/typecore.ml", [ "+compiler-libs" ], true ]
  |> List.map (fun (name, path, include_dirs, strict_sequence) ->
         name, { path = in_repository path; include_dirs; strict_sequence })

(* Sets up the state of the compiler as the driver does before type-checking
   [program]. *)
let typing_info { path; include_dirs; strict_sequence } =
  Clflags.dont_write_files := true;
  Clflags.strict_sequence := strict_sequence;
  set_include_dirs include_dirs;
  let output_prefix =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Filename.remove_extension (Filename.basename path))
  in
  let unit_info =
    Compile_common.unit_info_from_cu_or_output_prefix ~source_file:path
      Unit_info.Impl ~output_prefix
      ~compilation_unit:Compile_common.Inferred_from_output_prefix
  in
  Compile_common.with_info ~backend:Compile_common.(Opt Native)
    ~tool_name:"ocamlopt" ~dump_ext:"cmx" unit_info Fun.id

let program_benchmarks (name, ({ path; _ } as program)) =
  let open Codspeed in
  group name
    [ bench_with_setup "parse"
        ~setup:(fun () -> read_file path)
        (fun source -> parse ~path source);
      bench_with_setup "typecheck"
        ~setup:(fun () ->
          let info = typing_info program in
          info, parse ~path (read_file path))
        (fun (info, ast) ->
          try Compile_common.typecheck_impl info ast
          with exn -> fail_with_error exn)
    ]

(* Libraries *)

type library =
  { name : string;
    dir : string;
    exclude : string list;
    include_dirs : string list
  }

let libraries =
  [ (* Jane Street's statistical memory profiler. *)
    { name = "memtrace";
      dir = "external/memtrace/src";
      exclude = [];
      include_dirs = [ "+unix" ]
    };
    (* A reader of ELF, Mach-O and DWARF, used by the compiler. *)
    { name = "owee"; dir = "external/owee"; exclude = []; include_dirs = [] };
    (* Jane Street's extensions of the standard library, written with
       OxCaml's unboxed types, small integers and immutable arrays. The
       wrapper module is left out, so the modules are built unwrapped. *)
    { name = "stdlib_stable";
      dir = "otherlibs/stdlib_stable";
      exclude = [ "stdlib_stable.ml"; "stdlib_stable.mli" ];
      include_dirs = []
    } ]

let module_name file =
  String.capitalize_ascii (Filename.remove_extension (Filename.basename file))

let is_interface file = Filename.check_suffix file ".mli"

let dependencies path =
  let source = read_file path in
  Depend.free_structure_names := Depend.String.Set.empty;
  let bound = Depend.String.Map.empty in
  if is_interface path
  then Depend.add_signature bound (parse_interface ~path source)
  else Depend.add_implementation bound (parse ~path source);
  Depend.String.Set.elements !Depend.free_structure_names

(* The source files of [library], ordered so that every file comes after the
   interfaces it depends on and, for an implementation, after the
   implementations whose .cmx it reads, as dune orders them. *)
let build_order { dir; exclude; _ } =
  let dir = in_repository dir in
  let files =
    Sys.readdir dir |> Array.to_list
    |> List.filter (fun file ->
           (Filename.check_suffix file ".ml" || is_interface file)
           && not (List.mem file exclude))
    |> List.sort String.compare
    |> List.map (Filename.concat dir)
  in
  let interface name =
    List.find_opt
      (fun file -> is_interface file && String.equal (module_name file) name)
      files
  in
  (* The file whose compilation writes the .cmi of the module [name]. *)
  let cmi_source name =
    match interface name with
    | Some file -> Some file
    | None ->
      List.find_opt (fun file -> String.equal (module_name file) name) files
  in
  let implementation name =
    List.find_opt
      (fun file ->
        (not (is_interface file)) && String.equal (module_name file) name)
      files
  in
  let prerequisites file =
    let own = module_name file in
    let deps =
      dependencies file |> List.filter (fun name -> not (String.equal name own))
    in
    if is_interface file
    then List.filter_map cmi_source deps
    else
      Option.to_list (interface own)
      @ List.filter_map cmi_source deps
      @ List.filter_map implementation deps
  in
  let visited = Hashtbl.create 16 in
  let order = ref [] in
  let rec visit file =
    if not (Hashtbl.mem visited file)
    then begin
      Hashtbl.add visited file ();
      List.iter visit (prerequisites file);
      order := file :: !order
    end
  in
  List.iter visit files;
  List.rev !order

module Unix_for_owee = struct
  include Unix

  let create_process prog args stdin stdout stderr =
    Unix.create_process prog args stdin stdout stderr

  let waitpid flags pid = Unix.waitpid flags pid
end

module Compiler =
  (val Optcompile.native
         (module Unix_for_owee : Compiler_owee.Unix_intf.S)
         ~flambda2:Flambda2.lambda_to_cmm)

(* Symbol tables are kept between units, as the driver does when it compiles
   several implementations: Flambda 2 creates some constants once, when it is
   initialized. *)
let compile ~output_dir file =
  let output_prefix =
    Filename.concat output_dir
      (Filename.remove_extension (Filename.basename file))
  in
  try
    if is_interface file
    then Compiler.interface ~source_file:file ~output_prefix
    else
      Compiler.implementation ~start_from:Clflags.Compiler_pass.Parsing
        ~source_file:file ~output_prefix ~keep_symbol_tables:true
  with exn -> fail_with_error exn

type build =
  | Typecheck
  | Native of (unit -> unit)  (** Sets the optimization level. *)

let builds =
  [ "typecheck", Typecheck;
    "native_Oclassic", Native Clflags.set_oclassic;
    "native_O3", Native Clflags.set_o3 ]

(* Sets up the state of the compiler as the driver does for [build], with a
   fresh output directory. *)
let configure library build =
  let output_dir = Filename.temp_dir ("bench_" ^ library.name) "" in
  Clflags.dont_write_files := false;
  Clflags.strict_sequence := false;
  set_include_dirs (output_dir :: library.include_dirs);
  (match build with
   | Typecheck -> Clflags.stop_after := Some Clflags.Compiler_pass.Typing
   | Native set_optimization_level ->
     Clflags.stop_after := None;
     (* Only amd64 has an internal assembler: elsewhere, [as] runs in a
        child process, outside of what simulation measures. *)
     Oxcaml_flags.internal_assembler
       := String.equal Config.architecture "amd64";
     set_optimization_level ());
  output_dir

let library_benchmarks library =
  let files = build_order library in
  Codspeed.group library.name
    (List.map
       (fun (name, build) ->
         Codspeed.bench_with_setup name
           ~setup:(fun () -> configure library build)
           (fun output_dir -> List.iter (compile ~output_dir) files))
       builds)

let () =
  Clflags.set_target Clflags.Target.Native;
  Clflags.Opt_flag_handler.set Oxcaml_flags.opt_flag_handler;
  (* The heap reduction compacts after every unit once the process has
     allocated enough in total, which a benchmark process always does. *)
  Oxcaml_flags.heap_reduction_threshold := -1;
  ignore (Warnings.parse_options false "-a");
  Warnings.parse_alert_option "-all";
  Codspeed.main ~file:__FILE__
    [ Codspeed.group "frontend" (List.map program_benchmarks programs);
      Codspeed.group "library" (List.map library_benchmarks libraries) ]
