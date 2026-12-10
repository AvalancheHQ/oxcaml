(**************************************************************************)
(*                                                                        *)
(*                                 OCaml                                  *)
(*                                                                        *)
(*   All rights reserved.  This file is distributed under the terms of    *)
(*   the GNU Lesser General Public License version 2.1, with the          *)
(*   special exception on linking described in the file LICENSE.          *)
(*                                                                        *)
(**************************************************************************)

(* Benchmarks of the compiler frontend, through compiler-libs: parsing and
   type-checking of programs from the testsuite. *)

let rec repository_root dir =
  if Sys.file_exists (Filename.concat dir ".git")
  then dir
  else
    let parent = Filename.dirname dir in
    if String.equal parent dir
    then failwith "bench_compiler: run it from the repository"
    else repository_root parent

let fixtures_dir =
  Filename.concat (repository_root (Sys.getcwd ())) "testsuite/tests/misc"

let fixtures = [ "boyer.ml"; "nucleic.ml"; "sorts.ml" ]

let read_file path =
  In_channel.with_open_bin path (fun ic -> In_channel.input_all ic)

let parse ~path source =
  let lexbuf = Lexing.from_string source in
  Location.init lexbuf path;
  Parse.implementation lexbuf

(* Sets up the state of the compiler as the driver does before type-checking
   the implementation in [path]. *)
let typing_info path =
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

let fixture_benchmarks file =
  let path = Filename.concat fixtures_dir file in
  let open Codspeed in
  group
    (Filename.remove_extension file)
    [ bench_with_setup "parse"
        ~setup:(fun () -> read_file path)
        (fun source -> parse ~path source);
      bench_with_setup "typecheck"
        ~setup:(fun () -> typing_info path, parse ~path (read_file path))
        (fun (info, ast) -> Compile_common.typecheck_impl info ast)
    ]

let () =
  Clflags.dont_write_files := true;
  ignore (Warnings.parse_options false "-a");
  Warnings.parse_alert_option "-all";
  Codspeed.main ~file:__FILE__
    [ Codspeed.group "frontend" (List.map fixture_benchmarks fixtures) ]
