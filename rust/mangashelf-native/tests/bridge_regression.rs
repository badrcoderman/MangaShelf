use core::ffi::{c_char, c_int, c_void, CStr};
use core::ptr;
use core::sync::atomic::{AtomicI32, Ordering};
use mangashelf_native::bridge::*;
use std::sync::{Condvar, Mutex};
use std::thread;

extern "C" {
    fn malloc(size: usize) -> *mut c_void;
}

static DISPATCH_CALLS: AtomicI32 = AtomicI32::new(0);
static NET_CALLS: AtomicI32 = AtomicI32::new(0);
static OWNED_CALLS: AtomicI32 = AtomicI32::new(0);

unsafe extern "C" fn empty_dispatch(
    action: *const c_char,
    payload: *const c_char,
    output: *mut c_char,
    capacity: usize,
    needed: *mut usize,
) -> c_int {
    assert!(!action.is_null() && !payload.is_null());
    assert!(output.is_null() || capacity == 0 || *output == 0);
    assert!(needed.is_null() || *needed == 0);
    DISPATCH_CALLS.fetch_add(1, Ordering::SeqCst);
    assert_eq!(ms_bridge_is_vm_available(), 1);
    MS_BRIDGE_METHOD_NOT_FOUND
}

unsafe extern "C" fn response_dispatch(
    action: *const c_char,
    payload: *const c_char,
    output: *mut c_char,
    capacity: usize,
    needed: *mut usize,
) -> c_int {
    let response = b"{\"ok\":true}\0";
    let _ = empty_dispatch(action, payload, output, capacity, needed);
    if !needed.is_null() {
        *needed = response.len() - 1;
    }
    if capacity < response.len() {
        return MS_BRIDGE_BUFFER_TOO_SMALL;
    }
    assert!(!output.is_null());
    ptr::copy_nonoverlapping(response.as_ptr(), output as *mut u8, response.len());
    MS_BRIDGE_OK
}

fn reset_bridge() {
    ms_bridge_register_dispatcher(None);
    ms_bridge_register_net(None, None);
    DISPATCH_CALLS.store(0, Ordering::SeqCst);
    NET_CALLS.store(0, Ordering::SeqCst);
    OWNED_CALLS.store(0, Ordering::SeqCst);
}

#[test]
fn test_bridge_regression_suite() {
    // 1. absent dispatcher cannot be enabled
    reset_bridge();
    assert_eq!(ms_bridge_is_vm_available(), 0);
    ms_bridge_set_vm_available(9);
    assert_eq!(ms_bridge_is_vm_available(), 0);
    let mut output = *b"stale\0";
    let mut needed: usize = 123;
    unsafe {
        assert_eq!(
            ms_bridge_dispatch(
                b"ping\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                output.as_mut_ptr() as *mut c_char,
                output.len(),
                &mut needed
            ),
            MS_BRIDGE_NOT_STARTED
        );
    }
    assert_eq!(output[0], 0);
    assert_eq!(needed, 0);

    // 2. lifecycle stops subsequent calls
    reset_bridge();
    ms_bridge_register_dispatcher(Some(empty_dispatch));
    assert_eq!(ms_bridge_is_vm_available(), 1);
    unsafe {
        assert_eq!(
            ms_bridge_dispatch(
                b"ping\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                ptr::null_mut(),
                0,
                ptr::null_mut()
            ),
            MS_BRIDGE_METHOD_NOT_FOUND
        );
    }
    assert_eq!(DISPATCH_CALLS.load(Ordering::SeqCst), 1);
    ms_bridge_set_vm_available(0);
    assert_eq!(ms_bridge_is_vm_available(), 0);
    let mut output = *b"stale\0";
    let mut needed: usize = 123;
    unsafe {
        assert_eq!(
            ms_bridge_dispatch(
                b"ping\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                output.as_mut_ptr() as *mut c_char,
                output.len(),
                &mut needed
            ),
            MS_BRIDGE_NOT_STARTED
        );
    }
    assert_eq!(output[0], 0);
    assert_eq!(needed, 0);
    assert_eq!(DISPATCH_CALLS.load(Ordering::SeqCst), 1);
    ms_bridge_set_vm_available(-1);
    assert_eq!(ms_bridge_is_vm_available(), 1);
    ms_bridge_register_dispatcher(None);
    assert_eq!(ms_bridge_is_vm_available(), 0);
    ms_bridge_set_vm_available(1);
    assert_eq!(ms_bridge_is_vm_available(), 0);
    unsafe {
        assert_eq!(
            ms_bridge_dispatch(
                b"ping\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                ptr::null_mut(),
                0,
                ptr::null_mut()
            ),
            MS_BRIDGE_NOT_STARTED
        );
    }
    assert_eq!(DISPATCH_CALLS.load(Ordering::SeqCst), 1);

    // 3. dispatch outputs initialized
    reset_bridge();
    ms_bridge_register_dispatcher(Some(empty_dispatch));
    let mut output = *b"stale\0";
    let mut needed: usize = 123;
    unsafe {
        assert_eq!(
            ms_bridge_dispatch(
                b"unknown\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                output.as_mut_ptr() as *mut c_char,
                output.len(),
                &mut needed
            ),
            MS_BRIDGE_METHOD_NOT_FOUND
        );
        assert_eq!(output[0], 0);
        assert_eq!(needed, 0);
        output[0] = b'x';
        needed = 123;
        assert_eq!(
            ms_bridge_dispatch(
                b"unknown\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                output.as_mut_ptr() as *mut c_char,
                0,
                &mut needed
            ),
            MS_BRIDGE_METHOD_NOT_FOUND
        );
        assert_eq!(output[0], b'x');
        assert_eq!(needed, 0);
    }

    // 4. invalid inputs rejected without callback
    reset_bridge();
    ms_bridge_register_dispatcher(Some(empty_dispatch));
    let mut output = *b"stale\0";
    let mut needed: usize = 123;
    unsafe {
        assert_eq!(
            ms_bridge_dispatch(
                ptr::null(),
                b"{}\0".as_ptr() as *const c_char,
                output.as_mut_ptr() as *mut c_char,
                output.len(),
                &mut needed
            ),
            MS_BRIDGE_INVALID_ARG
        );
        assert_eq!(output[0], 0);
        assert_eq!(needed, 0);
        assert_eq!(
            ms_bridge_dispatch(
                b"ping\0".as_ptr() as *const c_char,
                ptr::null(),
                output.as_mut_ptr() as *mut c_char,
                output.len(),
                &mut needed
            ),
            MS_BRIDGE_INVALID_ARG
        );
        assert_eq!(
            ms_bridge_dispatch(
                b"ping\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                ptr::null_mut(),
                1,
                &mut needed
            ),
            MS_BRIDGE_INVALID_ARG
        );
        assert_eq!(DISPATCH_CALLS.load(Ordering::SeqCst), 0);
        assert_eq!(
            ms_bridge_dispatch(ptr::null(), ptr::null(), ptr::null_mut(), 0, ptr::null_mut()),
            MS_BRIDGE_INVALID_ARG
        );
    }

    // 5. dispatch preserves callback results
    reset_bridge();
    ms_bridge_register_dispatcher(Some(response_dispatch));
    let mut out32 = [b's'; 32];
    let mut needed: usize = 123;
    unsafe {
        assert_eq!(
            ms_bridge_dispatch(
                b"ping\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                out32.as_mut_ptr() as *mut c_char,
                out32.len(),
                &mut needed
            ),
            MS_BRIDGE_OK
        );
        let s = CStr::from_ptr(out32.as_ptr() as *const c_char).to_str().unwrap();
        assert_eq!(s, "{\"ok\":true}");
        assert_eq!(needed, s.len());
        out32.fill(b'x');
        assert_eq!(
            ms_bridge_dispatch(
                b"ping\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                out32.as_mut_ptr() as *mut c_char,
                1,
                &mut needed
            ),
            MS_BRIDGE_BUFFER_TOO_SMALL
        );
        assert_eq!(out32[0], 0);
        assert_eq!(out32[1], b'x');
        assert_eq!(needed, 11);
        assert_eq!(
            ms_bridge_dispatch(
                b"ping\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                ptr::null_mut(),
                0,
                &mut needed
            ),
            MS_BRIDGE_BUFFER_TOO_SMALL
        );
        assert_eq!(needed, 11);
    }

    // 6-8. network outputs & reentrant net callback
    unsafe extern "C" fn empty_net(
        req: *const c_char,
        body: *const u8,
        body_len: usize,
        resp: *mut *mut c_char,
        resp_body: *mut *mut u8,
        resp_len: *mut usize,
    ) {
        assert!(!req.is_null() && (!body.is_null() || body_len == 0));
        assert!(resp.is_null() || (*resp).is_null());
        assert!(resp_body.is_null() || (*resp_body).is_null());
        assert!(resp_len.is_null() || *resp_len == 0);
        NET_CALLS.fetch_add(1, Ordering::SeqCst);
        ms_bridge_register_net(Some(empty_net), None);
    }
    static mut RESP_JSON: [u8; 3] = *b"{}\0";
    static mut RESP_BYTES: [u8; 3] = [0, 1, 255];
    unsafe extern "C" fn response_net(
        req: *const c_char,
        body: *const u8,
        body_len: usize,
        resp: *mut *mut c_char,
        resp_body: *mut *mut u8,
        resp_len: *mut usize,
    ) {
        empty_net(req, body, body_len, resp, resp_body, resp_len);
        if !resp.is_null() {
            *resp = ptr::addr_of_mut!(RESP_JSON) as *mut c_char;
        }
        if !resp_body.is_null() {
            *resp_body = ptr::addr_of_mut!(RESP_BYTES) as *mut u8;
        }
        if !resp_len.is_null() {
            *resp_len = 3;
        }
    }

    reset_bridge();
    unsafe {
        let mut r: *mut c_char = ptr::addr_of_mut!(RESP_JSON) as *mut c_char;
        let mut b: *mut u8 = ptr::addr_of_mut!(RESP_BYTES) as *mut u8;
        let mut l: usize = 123;
        ms_bridge_invoke_net(b"{}\0".as_ptr() as *const c_char, ptr::null(), 0, &mut r, &mut b, &mut l);
        assert!(r.is_null() && b.is_null() && l == 0);

        ms_bridge_register_net(Some(empty_net), None);
        ms_bridge_invoke_net(ptr::null(), ptr::null(), 0, &mut r, &mut b, &mut l);
        assert_eq!(NET_CALLS.load(Ordering::SeqCst), 0);
        ms_bridge_invoke_net(b"{}\0".as_ptr() as *const c_char, ptr::null(), 1, &mut r, &mut b, &mut l);
        assert_eq!(NET_CALLS.load(Ordering::SeqCst), 0);

        ms_bridge_register_net(Some(response_net), None);
        ms_bridge_invoke_net(
            b"{}\0".as_ptr() as *const c_char,
            ptr::addr_of!(RESP_BYTES) as *const u8,
            3,
            &mut r,
            &mut b,
            &mut l,
        );
        assert_eq!(l, 3);
        assert!(!r.is_null() && !b.is_null());
    }

    // 9. in-flight call finishes after disable
    static GATE: (Mutex<(bool, bool)>, Condvar) = (Mutex::new((false, false)), Condvar::new());
    unsafe extern "C" fn blocked_dispatch(
        _action: *const c_char,
        _payload: *const c_char,
        _output: *mut c_char,
        _capacity: usize,
        _needed: *mut usize,
    ) -> c_int {
        let (lock, cv) = &GATE;
        let mut st = lock.lock().unwrap();
        st.0 = true;
        cv.notify_all();
        while !st.1 {
            st = cv.wait(st).unwrap();
        }
        MS_BRIDGE_OK
    }

    reset_bridge();
    ms_bridge_register_dispatcher(Some(blocked_dispatch));
    let handle = thread::spawn(|| unsafe {
        ms_bridge_dispatch(
            b"ping\0".as_ptr() as *const c_char,
            b"{}\0".as_ptr() as *const c_char,
            ptr::null_mut(),
            0,
            ptr::null_mut(),
        )
    });
    {
        let (lock, cv) = &GATE;
        let mut st = lock.lock().unwrap();
        while !st.0 {
            st = cv.wait(st).unwrap();
        }
        ms_bridge_set_vm_available(0);
        unsafe {
            assert_eq!(
                ms_bridge_dispatch(
                    b"ping\0".as_ptr() as *const c_char,
                    b"{}\0".as_ptr() as *const c_char,
                    ptr::null_mut(),
                    0,
                    ptr::null_mut()
                ),
                MS_BRIDGE_NOT_STARTED
            );
        }
        ms_bridge_register_dispatcher(None);
        assert_eq!(ms_bridge_is_vm_available(), 0);
        st.1 = true;
        cv.notify_all();
    }
    assert_eq!(handle.join().unwrap(), MS_BRIDGE_OK);

    // 10-12. owned dispatch lifecycle, error freeing, limits, embedded nul
    unsafe extern "C" fn owned_response(
        action: *const c_char,
        payload: *const c_char,
        output: *mut *mut c_char,
        length: *mut usize,
    ) -> c_int {
        assert!(!action.is_null() && !payload.is_null() && !output.is_null() && !length.is_null());
        assert_eq!(ms_bridge_is_vm_available(), 1);
        OWNED_CALLS.fetch_add(1, Ordering::SeqCst);
        let count = 100_000usize;
        let buf = malloc(count + 1) as *mut u8;
        assert!(!buf.is_null());
        ptr::write_bytes(buf, b'a', count);
        *buf.add(count) = 0;
        *output = buf as *mut c_char;
        *length = count;
        let act = CStr::from_ptr(action).to_bytes();
        if act == b"error" {
            return MS_BRIDGE_JAVA_EXCEPTION;
        }
        if act == b"oversize" {
            *length = MS_BRIDGE_MAX_RESPONSE_BYTES + 1;
        }
        if act == b"nul" {
            *buf.add(8) = 0;
        }
        MS_BRIDGE_OK
    }

    reset_bridge();
    ms_bridge_register_dispatchers(Some(response_dispatch), Some(owned_response));
    unsafe {
        let mut out_ptr: *mut c_char = ptr::null_mut();
        let mut len: usize = 0;
        assert_eq!(
            ms_bridge_dispatch_owned(
                b"large\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                &mut out_ptr,
                &mut len
            ),
            MS_BRIDGE_OK
        );
        assert_eq!(len, 100_000);
        assert_eq!(*out_ptr.add(len), 0);
        assert_eq!(OWNED_CALLS.load(Ordering::SeqCst), 1);
        assert_eq!(DISPATCH_CALLS.load(Ordering::SeqCst), 0);
        ms_bridge_free_string(out_ptr);

        ms_bridge_register_dispatcher(Some(response_dispatch));
        assert_eq!(
            ms_bridge_dispatch_owned(
                b"small\0".as_ptr() as *const c_char,
                b"{}\0".as_ptr() as *const c_char,
                &mut out_ptr,
                &mut len
            ),
            MS_BRIDGE_OK
        );
        assert_eq!(CStr::from_ptr(out_ptr).to_str().unwrap(), "{\"ok\":true}");
        assert_eq!(len, 11);
        ms_bridge_free_string(out_ptr);

        reset_bridge();
        ms_bridge_register_dispatchers(None, Some(owned_response));
        for (act, exp) in [
            (b"error\0".as_ptr(), MS_BRIDGE_JAVA_EXCEPTION),
            (b"oversize\0".as_ptr(), MS_BRIDGE_BUFFER_TOO_SMALL),
            (b"nul\0".as_ptr(), MS_BRIDGE_INVALID_RESPONSE),
        ] {
            out_ptr = 1 as *mut c_char;
            len = 99;
            assert_eq!(
                ms_bridge_dispatch_owned(act as *const c_char, b"{}\0".as_ptr() as *const c_char, &mut out_ptr, &mut len),
                exp
            );
            assert!(out_ptr.is_null() && len == 0);
        }
    }
}
