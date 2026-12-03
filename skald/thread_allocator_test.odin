package skald

import "base:intrinsics"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"

// A cmd_thread worker runs with the dispatching thread's allocator, so an app
// under mem.Tracking_Allocator sees no false leaks (payload freed on the
// worker) and no bad-free panic (worker's result freed on the main thread).

@(private = "file")
TA_Msg :: struct { s: string }

@(private = "file")
ta_work :: proc(payload: string) -> TA_Msg {
	delete(payload)
	return {strings.clone("result")}
}

@(test)
cmd_thread_worker_uses_dispatch_allocator :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	pool: Thread_Pool(TA_Msg) // wake_id 0: no SDL wake needed
	pool.msgs = make([dynamic]TA_Msg)

	cmd := cmd_thread(TA_Msg, strings.clone("payload"), ta_work)
	thread_op_spawn(cmd.thread_op, &pool)
	for intrinsics.atomic_load(&pool.active) > 0 { time.sleep(time.Millisecond) }
	time.sleep(5 * time.Millisecond) // let the runner free its Job + Op

	testing.expect_value(t, len(pool.msgs), 1)
	if len(pool.msgs) == 1 { delete(pool.msgs[0].s) } // panics if the worker used another allocator
	delete(pool.msgs)

	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
