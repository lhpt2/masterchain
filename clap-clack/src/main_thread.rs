//! The CLAP main thread: on macOS the app's main thread (GCD), elsewhere a thread of its own
//! with a small loop. Plugins' main-thread callbacks they ask for are answered there
//! ([`wake`]: the loop looks at the instances' flags).

/// Raw values that are only used on the main thread.
pub(crate) struct Send_<T>(pub T);
unsafe impl<T> Send for Send_<T> {}

#[cfg(target_os = "macos")]
mod platform {
    use std::ffi::{c_int, c_void};

    #[repr(C)]
    struct DispatchQueue {
        _private: [u8; 0],
    }

    extern "C" {
        static _dispatch_main_q: DispatchQueue;
        fn dispatch_sync_f(queue: *const DispatchQueue, context: *mut c_void, work: extern "C" fn(*mut c_void));
        fn dispatch_async_f(queue: *const DispatchQueue, context: *mut c_void, work: extern "C" fn(*mut c_void));
        fn pthread_main_np() -> c_int;
    }

    fn main_queue() -> *const DispatchQueue {
        unsafe { &_dispatch_main_q as *const DispatchQueue }
    }

    pub(crate) fn is_main_thread() -> bool {
        unsafe { pthread_main_np() != 0 }
    }

    pub(crate) fn run<R: Send + 'static, F: FnOnce() -> R + Send + 'static>(f: F) -> R {
        if is_main_thread() {
            return f();
        }
        struct Job<F, R> {
            f: Option<F>,
            result: Option<R>,
        }
        extern "C" fn trampoline<F: FnOnce() -> R, R>(context: *mut c_void) {
            let job = unsafe { &mut *(context as *mut Job<F, R>) };
            if let Some(f) = job.f.take() {
                job.result = Some(f());
            }
        }
        let mut job: Job<F, R> = Job { f: Some(f), result: None };
        unsafe { dispatch_sync_f(main_queue(), &mut job as *mut Job<F, R> as *mut c_void, trampoline::<F, R>) };
        job.result.expect("CLAP main thread job")
    }

    /// Plugins asked for callbacks: answered on the main queue soon.
    pub(crate) fn wake() {
        extern "C" fn callbacks(_: *mut c_void) {
            crate::answer_callbacks();
        }
        unsafe { dispatch_async_f(main_queue(), std::ptr::null_mut(), callbacks) };
    }
}

#[cfg(not(target_os = "macos"))]
mod platform {
    use std::sync::mpsc::{channel, RecvTimeoutError, Sender};
    use std::sync::{Mutex, OnceLock};
    use std::time::Duration;

    type Job = Box<dyn FnOnce() + Send>;

    struct Handle {
        jobs: Mutex<Sender<Option<Job>>>,
        thread: std::thread::ThreadId,
    }

    static MAIN: OnceLock<Handle> = OnceLock::new();

    fn handle() -> &'static Handle {
        MAIN.get_or_init(|| {
            let (tx, rx) = channel::<Option<Job>>();
            let (id_tx, id_rx) = channel();
            std::thread::Builder::new()
                .name("clap-main".into())
                .spawn(move || {
                    let _ = id_tx.send(std::thread::current().id());
                    loop {
                        // Jobs, and every 20 ms the plugins' callback requests.
                        match rx.recv_timeout(Duration::from_millis(20)) {
                            Ok(Some(job)) => job(),
                            Ok(None) | Err(RecvTimeoutError::Timeout) => {}
                            Err(RecvTimeoutError::Disconnected) => break,
                        }
                        crate::answer_callbacks();
                    }
                })
                .expect("CLAP main thread");
            Handle { jobs: Mutex::new(tx), thread: id_rx.recv().expect("CLAP main thread id") }
        })
    }

    pub(crate) fn is_main_thread() -> bool {
        MAIN.get().is_some_and(|h| h.thread == std::thread::current().id())
    }

    pub(crate) fn run<R: Send + 'static, F: FnOnce() -> R + Send + 'static>(f: F) -> R {
        if is_main_thread() {
            return f();
        }
        let (tx, rx) = channel();
        let job: Job = Box::new(move || {
            let _ = tx.send(f());
        });
        handle().jobs.lock().unwrap().send(Some(job)).expect("CLAP main thread gone");
        rx.recv().expect("CLAP main thread job")
    }

    pub(crate) fn wake() {
        if let Some(h) = MAIN.get() {
            let _ = h.jobs.lock().unwrap().send(None);
        }
    }
}

pub(crate) use platform::{run, wake};
