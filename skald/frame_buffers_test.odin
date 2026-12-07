package skald

import "core:sync"
import "core:testing"
import vk "vendor:vulkan"

// Two frames are in flight, so uploading one must neither touch nor free the
// buffers the GPU may still be reading for the other, and a frame must draw
// from the buffers it uploaded. The Vulkan entry points are proc variables:
// a stub device records what is written and destroyed.

@(private = "file")
FB_MAX :: 32
@(private = "file")
Fb_Device :: struct {
	buffers:   u64,
	memories:  u64,
	bound:     [FB_MAX]u64,      // buffer handle -> memory handle
	memory:    [FB_MAX][4096]u8, // by memory handle
	destroyed: [FB_MAX]bool,     // by buffer handle
}
@(private = "file")
fb: Fb_Device
@(private = "file")
fb_lock: sync.Mutex // held while the stub is installed

// The entry points this test replaces, as they were before it.
@(private = "file")
Fb_Procs :: struct {
	create:  vk.ProcCreateBuffer,
	reqs:    vk.ProcGetBufferMemoryRequirements,
	alloc:   vk.ProcAllocateMemory,
	bind:    vk.ProcBindBufferMemory,
	map_mem: vk.ProcMapMemory,
	unmap:   vk.ProcUnmapMemory,
	free:    vk.ProcFreeMemory,
	destroy: vk.ProcDestroyBuffer,
}

// fb_stub_device installs the stub and returns what it replaced. The entry
// points are process-wide: tests in this file take turns, and no other test
// may reach them.
@(private = "file")
fb_stub_device :: proc() -> Fb_Procs {
	sync.lock(&fb_lock)
	saved := Fb_Procs{
		vk.CreateBuffer, vk.GetBufferMemoryRequirements, vk.AllocateMemory, vk.BindBufferMemory,
		vk.MapMemory, vk.UnmapMemory, vk.FreeMemory, vk.DestroyBuffer,
	}
	fb = {}
	vk.CreateBuffer = proc "system" (_: vk.Device, _: ^vk.BufferCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.Buffer) -> vk.Result {
		fb.buffers += 1
		out^ = vk.Buffer(fb.buffers)
		return .SUCCESS
	}
	vk.GetBufferMemoryRequirements = proc "system" (_: vk.Device, _: vk.Buffer, out: [^]vk.MemoryRequirements) {
		out[0] = {size = 4096, alignment = 1, memoryTypeBits = 1}
	}
	vk.AllocateMemory = proc "system" (_: vk.Device, _: ^vk.MemoryAllocateInfo, _: ^vk.AllocationCallbacks, out: ^vk.DeviceMemory) -> vk.Result {
		fb.memories += 1
		out^ = vk.DeviceMemory(fb.memories)
		return .SUCCESS
	}
	vk.BindBufferMemory = proc "system" (_: vk.Device, buf: vk.Buffer, mem: vk.DeviceMemory, _: vk.DeviceSize) -> vk.Result {
		fb.bound[u64(buf)] = u64(mem)
		return .SUCCESS
	}
	vk.MapMemory = proc "system" (_: vk.Device, mem: vk.DeviceMemory, _, _: vk.DeviceSize, _: vk.MemoryMapFlags, out: ^rawptr) -> vk.Result {
		out^ = &fb.memory[u64(mem)]
		return .SUCCESS
	}
	vk.UnmapMemory   = proc "system" (_: vk.Device, _: vk.DeviceMemory) {}
	vk.FreeMemory    = proc "system" (_: vk.Device, _: vk.DeviceMemory, _: ^vk.AllocationCallbacks) {}
	vk.DestroyBuffer = proc "system" (_: vk.Device, buf: vk.Buffer, _: ^vk.AllocationCallbacks) {
		fb.destroyed[u64(buf)] = true
	}
	return saved
}

@(private = "file")
fb_restore_device :: proc(p: Fb_Procs) {
	vk.CreateBuffer, vk.GetBufferMemoryRequirements, vk.AllocateMemory, vk.BindBufferMemory = p.create, p.reqs, p.alloc, p.bind
	vk.MapMemory, vk.UnmapMemory, vk.FreeMemory, vk.DestroyBuffer = p.map_mem, p.unmap, p.free, p.destroy
	sync.unlock(&fb_lock)
}

// fb_indices is what the device holds for an index buffer.
@(private = "file")
fb_indices :: proc(buf: vk.Buffer) -> [4096]u8 {
	return fb.memory[fb.bound[u64(buf)]]
}

@(test)
frames_in_flight_do_not_share_buffers :: proc(t: ^testing.T) {
	saved := fb_stub_device()
	defer fb_restore_device(saved)
	r := new(Renderer)
	defer free(r)
	r.cur = new(Window_Target)
	defer free(r.cur)
	r.mem_props.memoryTypeCount = 1
	r.mem_props.memoryTypes[0].propertyFlags = {.HOST_VISIBLE, .HOST_COHERENT}

	b: Batch
	defer batch_destroy(&b)
	// Uploads a frame in `slot` and returns the index buffer it will draw from.
	upload :: proc(t: ^testing.T, r: ^Renderer, b: ^Batch, slot: u32, indices: int, value: u32) -> vk.Buffer {
		resize(&b.vertices, 1)
		clear(&b.indices)
		for _ in 0 ..< indices { append(&b.indices, value) }
		r.cur.cur_slot = slot
		target_upload_batch(r, r.cur, b)
		_, ibuf, ok := target_batch_buffers(r.cur)
		testing.expect(t, ok, "an uploaded frame has no buffers to draw from")
		return ibuf
	}
	holds :: proc(buf: vk.Buffer, value: u32) -> bool {
		mem := fb_indices(buf)
		return (^u32)(&mem[0])^ == value
	}

	first := upload(t, r, &b, 0, 8, 0xAAAAAAAA)
	testing.expect(t, holds(first, 0xAAAAAAAA), "slot 0 does not draw from what it uploaded")
	before := fb_indices(first)

	// Same size: the other slot must not write into it.
	second := upload(t, r, &b, 1, 8, 0xBBBBBBBB)
	testing.expect(t, holds(second, 0xBBBBBBBB), "slot 1 does not draw from what it uploaded")
	testing.expect(t, fb_indices(first) == before, "slot 1 overwrote the buffer of slot 0")

	// Growing: the other slot must not free it.
	upload(t, r, &b, 1, 512, 0xCCCCCCCC)
	testing.expect(t, !fb.destroyed[u64(first)], "slot 1 destroyed the buffer of slot 0")
	testing.expect(t, fb_indices(first) == before, "slot 1 overwrote the buffer of slot 0 while growing")

	// Its own slot may replace it: frame_begin has waited on its fence.
	upload(t, r, &b, 0, 512, 0xDDDDDDDD)
	testing.expect(t, fb.destroyed[u64(first)], "a growing slot keeps its old buffer")
}

// A buffer that failed to grow leaves the frame nothing to draw from.
@(test)
failed_growth_leaves_no_buffers :: proc(t: ^testing.T) {
	saved := fb_stub_device()
	defer fb_restore_device(saved)
	vk.CreateBuffer = proc "system" (_: vk.Device, _: ^vk.BufferCreateInfo, _: ^vk.AllocationCallbacks, _: ^vk.Buffer) -> vk.Result {
		return .ERROR_OUT_OF_DEVICE_MEMORY
	}
	r := new(Renderer)
	defer free(r)
	r.cur = new(Window_Target)
	defer free(r.cur)

	b: Batch
	defer batch_destroy(&b)
	resize(&b.vertices, 1)
	append(&b.indices, 0)
	target_upload_batch(r, r.cur, &b)
	_, _, ok := target_batch_buffers(r.cur)
	testing.expect(t, !ok, "a frame draws from buffers that failed to grow")
}
