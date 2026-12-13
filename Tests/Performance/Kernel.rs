#![no_std]

#[repr(C)]
pub struct Key {
    key: u32,
    size: u32,
    replay: f32,
}
#[repr(C)]
#[derive(Default)]
pub struct ResultFrame {
    mean: f64,
    rpm: f64,
    maximum: f64,
    valid: u32,
    errors: u32,
}

extern "C" {
    fn IOConnectCallStructMethod(
        conn: u32, selector: u32, input: *const u8, input_len: usize,
        output: *mut u8, output_len: *mut usize,
    ) -> i32;
}

/// SAFETY: the Swift runner supplies n contiguous Keys and a distinct writable output.
#[no_mangle]
pub unsafe extern "C" fn bench_rust(conn: u32, keys: *const Key, n: u32, out: *mut ResultFrame) {
    let mut r = ResultFrame::default();
    if n < 3 {
        r.errors = 1;
        *out = r;
        return;
    }
    for i in 0..n {
        let k = &*keys.add(i as usize);
        let mut value = k.replay;
        if conn != 0 {
            // Same two read-only requests and checked layout as Kernel.c.
            let mut request = [0u8; 80];
            let mut reply = [0u8; 80];
            request[..4].copy_from_slice(&k.key.to_ne_bytes());
            request[28..32].copy_from_slice(&k.size.to_ne_bytes());
            request[42] = if k.size == 0 { 9 } else { 5 };
            let mut len = reply.len();
            let rc = IOConnectCallStructMethod(conn, 2, request.as_ptr(), request.len(),
                                               reply.as_mut_ptr(), &mut len);
            if rc != 0 || len != reply.len() || reply[40] != (if k.size == 0 { 0x84 } else { 0 }) {
                r.errors += 1;
                continue;
            }
            value = f32::from_ne_bytes([reply[48],reply[49],reply[50],reply[51]]);
        }
        if k.size == 0 { continue; }
        if i == n-2 { r.rpm = value as f64; }
        else if i == n-1 { r.maximum = value as f64; }
        else if value > 1.0 && value < 128.0 {
            r.mean += value as f64;
            r.valid += 1;
        }
    }
    if r.valid > 0 { r.mean /= r.valid as f64; }
    *out = r;
}

#[repr(C)]
pub struct Ticks {
    group: u32,
    old_busy: u32,
    old_idle: u32,
    busy: u32,
    idle: u32,
}
#[repr(C)]
pub struct Usage {
    total: f64,
    efficiency: f64,
    super_core: f64,
}
fn percent(active: u64, ticks: u64) -> f64 {
    if ticks == 0 { -1.0 } else { 100.0 * active as f64 / ticks as f64 }
}

/// SAFETY: rows points to count contiguous tick records.
#[no_mangle]
pub unsafe extern "C" fn usage_rust(rows: *const Ticks, count: u32) -> Usage {
    let mut busy = [0u64; 2];
    let mut ticks = [0u64; 2];
    for r in core::slice::from_raw_parts(rows, count as usize) {
        let group = (r.group != 0) as usize;
        let active = r.busy.wrapping_sub(r.old_busy) as u64;
        busy[group] += active;
        ticks[group] += active + r.idle.wrapping_sub(r.old_idle) as u64;
    }
    Usage {
        total: percent(busy[0] + busy[1], ticks[0] + ticks[1]),
        efficiency: percent(busy[0], ticks[0]),
        super_core: percent(busy[1], ticks[1]),
    }
}
