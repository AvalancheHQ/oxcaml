(**************************************************************************)
(*                                                                        *)
(*                                 OCaml                                  *)
(*                                                                        *)
(*   All rights reserved.  This file is distributed under the terms of    *)
(*   the GNU Lesser General Public License version 2.1, with the          *)
(*   special exception on linking described in the file LICENSE.          *)
(*                                                                        *)
(**************************************************************************)

(* Benchmarks of the code generated for real libraries, built from the
   sources vendored in the repository, on fixed inputs:

   - [owee]: Jane Street's reader of object files, on an ELF object with
     DWARF debug information (built by bench/Makefile from a C file that does
     not change with the compiler);
   - [memtrace]: Jane Street's memory profiler, writing and analysing a trace
     of allocations with real call stacks;
   - [str]: regular expressions over the changelog of OCaml. *)

let build_dir = Filename.dirname Sys.executable_name

let read_file path =
  In_channel.with_open_bin path (fun ic -> In_channel.input_all ic)

(* owee *)

let map_file path : Owee_buf.t =
  let fd = Unix.openfile path [ Unix.O_RDONLY ] 0 in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
      Unix.map_file fd Bigarray.int8_unsigned Bigarray.c_layout false [| -1 |]
      |> Bigarray.array1_of_genarray)

let elf_object = lazy (map_file (Filename.concat build_dir "elf_input.o"))

(* What a linker or a symbolizer reads: the symbols, and every relocation
   with the name of its symbol. *)
let symbols_and_relocations buf =
  let _header, sections = Owee_elf.read_elf buf in
  let names =
    Option.value ~default:[||] (Owee_elf.build_symbol_names buf sections)
  in
  let by_symbol = Hashtbl.create 256 in
  Array.iter
    (fun (section : Owee_elf.section) ->
      if String.starts_with ~prefix:".rela" section.sh_name_str
      then
        Owee_elf.extract_rela_relocations buf sections
          ~rela_section_name:section.sh_name_str
        |> List.iter (fun (r : Owee_elf.relocation) ->
               let count =
                 Option.value ~default:0 (Hashtbl.find_opt by_symbol r.r_symbol)
               in
               Hashtbl.replace by_symbol r.r_symbol (count + 1)))
    sections;
  Array.length names + Hashtbl.length by_symbol

(* The line tables, as a debugger or a profiler decodes them: the number of
   rows of every source file. *)
let line_table buf =
  let _header, sections = Owee_elf.read_elf buf in
  match Owee_elf.find_section_body buf sections ~section_name:".debug_line" with
  | None -> failwith "owee: no .debug_line section"
  | Some body ->
    let pointers_to_other_sections =
      Owee_elf.debug_line_pointers buf sections
    in
    let rows = Hashtbl.create 64 in
    let rec chunks cursor =
      match Owee_debug_line.read_chunk cursor ~pointers_to_other_sections with
      | None -> ()
      | Some (header, cursor) ->
        Owee_debug_line.fold_rows (header, cursor)
          (fun header state () ->
            let file =
              Option.value ~default:""
                (Owee_debug_line.get_filename header state)
            in
            let count = Option.value ~default:0 (Hashtbl.find_opt rows file) in
            Hashtbl.replace rows file (count + 1))
          ();
        chunks cursor
    in
    chunks (Owee_buf.cursor body);
    Hashtbl.fold (fun _ count total -> total + count) rows 0

(* memtrace *)

(* Real call stacks, of different depths through different functions. *)
let rec descend path depth =
  if depth = 0
  then Printexc.get_callstack 64
  else if path land 1 = 0
  then left (path lsr 1) (depth - 1)
  else right (path lsr 1) (depth - 1)

and[@inline never] [@local never] left path depth =
  Sys.opaque_identity (descend path depth)

and[@inline never] [@local never] right path depth =
  Sys.opaque_identity (descend (path * 3) depth)

let callstacks =
  lazy (Array.init 256 (fun i -> descend (i * 7919) (8 + (i mod 32))))

let trace_info : Memtrace.Trace.Info.t =
  { sample_rate = 1e-4;
    word_size = Sys.word_size;
    executable_name = "bench_libraries";
    host_name = "bench";
    ocaml_runtime_params = "";
    pid = 0L;
    start_time = Memtrace.Trace.Timestamp.of_int64 0L;
    context = None
  }

(* A program that allocates from all of [callstacks], and whose objects are
   mostly collected young, sometimes promoted and sometimes kept alive. *)
let write_trace ~allocations path =
  let callstacks = Lazy.force callstacks in
  let fd =
    Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o644
  in
  let writer =
    Memtrace.Trace.Writer.create fd ~getpid:(fun () -> 0L) trace_info
  in
  let random = Random.State.make [| 42 |] in
  let live = Queue.create () in
  for i = 1 to allocations do
    let now = Memtrace.Trace.Timestamp.of_int64 (Int64.of_int (i * 10)) in
    let callstack =
      callstacks.(Random.State.int random (Array.length callstacks))
    in
    let id =
      Memtrace.Trace.Writer.put_alloc_with_raw_backtrace writer now
        ~length:(1 + Random.State.int random 16)
        ~nsamples:1 ~source:Minor ~callstack
    in
    Queue.push id live;
    if Queue.length live > 64
    then begin
      let id = Queue.pop live in
      match Random.State.int random 10 with
      | 0 -> Memtrace.Trace.Writer.put_promote writer now id
      | 1 -> ()
      | _ -> Memtrace.Trace.Writer.put_collect writer now id
    end
  done;
  Memtrace.Trace.Writer.close writer

(* What a viewer computes first: the allocated words of every function. *)
let analyse_trace path =
  let reader = Memtrace.Trace.Reader.open_ ~filename:path in
  let words = Hashtbl.create 64 in
  Memtrace.Trace.Reader.iter reader ~parse_backtraces:true (fun _time event ->
      match event with
      | Alloc { length; backtrace_buffer; backtrace_length; _ } ->
        for i = 0 to backtrace_length - 1 do
          List.iter
            (fun (location : Memtrace.Trace.Location.t) ->
              let total =
                Option.value ~default:0
                  (Hashtbl.find_opt words location.defname)
              in
              Hashtbl.replace words location.defname (total + length))
            (Memtrace.Trace.Reader.lookup_location_code reader
               backtrace_buffer.(i))
        done
      | Promote _ | Collect _ -> ());
  Memtrace.Trace.Reader.close reader;
  Hashtbl.length words

let trace_file () = Filename.temp_file "bench_memtrace" ".ctf"

(* str *)

let changelog =
  lazy (read_file (Filename.concat build_dir "../../Changes"))

let issue = Str.regexp {|\(GPR\|MPR\|PR\)?#\([0-9]+\)|}

(* The number of references to every issue. *)
let count_issue_references text =
  let counts = Hashtbl.create 1024 in
  let rec loop pos =
    match Str.search_forward issue text pos with
    | exception Not_found -> ()
    | _ ->
      let number = Str.matched_group 2 text in
      let count = Option.value ~default:0 (Hashtbl.find_opt counts number) in
      Hashtbl.replace counts number (count + 1);
      loop (Str.match_end ())
  in
  loop 0;
  Hashtbl.length counts

(* The changelog in Markdown, with links to the issues. *)
let link_issues text =
  Str.global_replace issue
    {|[\0](https://github.com/ocaml/ocaml/issues/\2)|}
    text
  |> String.length

let benchmarks =
  let open Codspeed in
  [ group "owee"
      [ bench_with_setup "symbols_and_relocations"
          ~setup:(fun () -> Lazy.force elf_object)
          symbols_and_relocations;
        bench_with_setup "line_table"
          ~setup:(fun () -> Lazy.force elf_object)
          line_table ];
    group "memtrace"
      [ bench_with_setup "write_trace_20000" ~setup:trace_file
          (write_trace ~allocations:20_000);
        bench_with_setup "analyse_trace_20000"
          ~setup:(fun () ->
            let path = trace_file () in
            write_trace ~allocations:20_000 path;
            path)
          analyse_trace ];
    group "str"
      [ bench_with_setup "count_issue_references"
          ~setup:(fun () -> Lazy.force changelog)
          count_issue_references;
        bench_with_setup "link_issues"
          ~setup:(fun () -> Lazy.force changelog)
          link_issues ] ]

let () = Codspeed.main ~file:__FILE__ benchmarks
