/**************************************************************************/
/*                                                                        */
/*                                 OCaml                                  */
/*                                                                        */
/*   All rights reserved.  This file is distributed under the terms of    */
/*   the GNU Lesser General Public License version 2.1, with the          */
/*   special exception on linking described in the file LICENSE.          */
/*                                                                        */
/**************************************************************************/

/* OCaml bindings to the CodSpeed instrument-hooks C library. */

#define CAML_NAME_SPACE
#include <caml/alloc.h>
#include <caml/callback.h>
#include <caml/fail.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>

#include <stdint.h>
#include <unistd.h>

#include "core.h"

static InstrumentHooks *hooks = NULL;

value caml_codspeed_init(value unit)
{
  (void)unit;
  if (hooks == NULL) hooks = instrument_hooks_init();
  return Val_bool(hooks != NULL);
}

value caml_codspeed_deinit(value unit)
{
  (void)unit;
  if (hooks != NULL) {
    instrument_hooks_deinit(hooks);
    hooks = NULL;
  }
  return Val_unit;
}

value caml_codspeed_is_instrumented(value unit)
{
  (void)unit;
  return Val_bool(hooks != NULL && instrument_hooks_is_instrumented(hooks));
}

value caml_codspeed_set_integration(value name, value version)
{
  return Val_int(instrument_hooks_set_integration(hooks, String_val(name),
                                                  String_val(version)));
}

value caml_codspeed_set_environment(value section, value key, value v)
{
  return Val_int(instrument_hooks_set_environment(
      hooks, String_val(section), String_val(key), String_val(v)));
}

value caml_codspeed_write_environment(value unit)
{
  (void)unit;
  return Val_int(instrument_hooks_write_environment(hooks, getpid()));
}

value caml_codspeed_start_benchmark(value unit)
{
  (void)unit;
  return Val_int(instrument_hooks_start_benchmark(hooks));
}

value caml_codspeed_stop_benchmark(value unit)
{
  (void)unit;
  return Val_int(instrument_hooks_stop_benchmark(hooks));
}

value caml_codspeed_set_executed_benchmark(value uri)
{
  return Val_int(instrument_hooks_set_executed_benchmark(hooks, getpid(),
                                                         String_val(uri)));
}

value caml_codspeed_add_benchmark_markers(value start, value stop)
{
  int32_t pid = getpid();
  uint8_t res = instrument_hooks_add_marker(
      hooks, pid, MARKER_TYPE_BENCHMARK_START, (uint64_t)Int64_val(start));
  if (res != 0) return Val_int(res);
  return Val_int(instrument_hooks_add_marker(
      hooks, pid, MARKER_TYPE_BENCHMARK_END, (uint64_t)Int64_val(stop)));
}

int64_t caml_codspeed_current_timestamp(value unit)
{
  (void)unit;
  return (int64_t)instrument_hooks_current_timestamp();
}

value caml_codspeed_current_timestamp_byte(value unit)
{
  return caml_copy_int64(caml_codspeed_current_timestamp(unit));
}

/* Every benchmark runs below this frame: CodSpeed uses it as the root of
   the flamegraphs. It must keep its name and must never be inlined. */
__attribute__((noinline)) value __codspeed_root_frame__run(value f)
{
  return caml_callback_exn(f, Val_unit);
}

static void raise_if_exception(value res)
{
  if (Is_exception_result(res)) caml_raise(Extract_exception(res));
}

/* Runs [f ()] below the root frame. */
value caml_codspeed_run(value f)
{
  CAMLparam1(f);
  CAMLlocal1(res);
  res = __codspeed_root_frame__run(f);
  raise_if_exception(res);
  CAMLreturn(Val_unit);
}

/* Measures a single run of [f ()] under CPU simulation. Every instruction
   between the start and the stop of the measurement is counted, so this
   window is kept as tight as possible around the benchmarked code. */
value caml_codspeed_measure_once(value f)
{
  CAMLparam1(f);
  CAMLlocal1(res);
  if (instrument_hooks_start_benchmark_inline(hooks) != 0)
    caml_failwith("codspeed: failed to start the benchmark");
  res = __codspeed_root_frame__run(f);
  if (instrument_hooks_stop_benchmark_inline(hooks) != 0)
    caml_failwith("codspeed: failed to stop the benchmark");
  raise_if_exception(res);
  CAMLreturn(Val_unit);
}

value caml_codspeed_getpid(value unit)
{
  (void)unit;
  return Val_int(getpid());
}
