//! The CLAP main thread: on macOS the app's main thread (GCD), elsewhere a thread of its own
//! with an event loop – as plugins on Linux (DPF, JUCE, …) need it. There, the loop waits (poll)
//! on a wake-up pipe, the file descriptors plugins registered and the X11 connection of the
//! plugin windows, and fires the plugins' timers. Callbacks plugins ask for are answered on the
//! main thread ([`wake`]).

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
    use crate::linux;
    use std::sync::mpsc::{channel, Receiver, Sender};
    use std::sync::{Mutex, OnceLock};

    type Job = Box<dyn FnOnce() + Send>;

    struct Handle {
        jobs: Mutex<Sender<Job>>,
        wake: i32,
        thread: std::thread::ThreadId,
    }

    static MAIN: OnceLock<Handle> = OnceLock::new();

    fn handle() -> &'static Handle {
        MAIN.get_or_init(|| {
            let mut fds = [0i32; 2];
            unsafe {
                libc::pipe2(fds.as_mut_ptr(), libc::O_NONBLOCK | libc::O_CLOEXEC);
            }
            let (tx, rx) = channel::<Job>();
            let (id_tx, id_rx) = channel();
            let wake_read = fds[0];
            std::thread::Builder::new()
                .name("clap-main".into())
                .spawn(move || {
                    let _ = id_tx.send(std::thread::current().id());
                    event_loop(rx, wake_read);
                })
                .expect("CLAP main thread");
            Handle { jobs: Mutex::new(tx), wake: fds[1], thread: id_rx.recv().expect("CLAP main thread id") }
        })
    }

    pub(crate) fn is_main_thread() -> bool {
        MAIN.get().is_some_and(|h| h.thread == std::thread::current().id())
    }

    fn poke(h: &Handle) {
        unsafe {
            libc::write(h.wake, [1u8].as_ptr() as *const _, 1);
        }
    }

    pub(crate) fn run<R: Send + 'static, F: FnOnce() -> R + Send + 'static>(f: F) -> R {
        if is_main_thread() {
            return f();
        }
        let h = handle();
        let (tx, rx) = channel();
        let job: Job = Box::new(move || {
            let _ = tx.send(f());
        });
        h.jobs.lock().unwrap().send(job).expect("CLAP main thread gone");
        poke(h);
        rx.recv().expect("CLAP main thread job")
    }

    /// Plugins asked for callbacks (or a window wants resizing): the loop looks soon.
    pub(crate) fn wake() {
        if let Some(h) = MAIN.get() {
            poke(h);
        }
    }

    fn event_loop(jobs: Receiver<Job>, wake: i32) {
        loop {
            // What to wait for: the wake-up pipe, plugins' file descriptors, the X11 connection.
            let (mut pollfds, timeout) = linux::poll_set(wake);
            unsafe {
                libc::poll(pollfds.as_mut_ptr(), pollfds.len() as libc::nfds_t, timeout);
            }
            let mut buffer = [0u8; 64];
            while unsafe { libc::read(wake, buffer.as_mut_ptr() as *mut _, buffer.len()) } > 0 {}
            // Jobs from other threads.
            while let Ok(job) = jobs.try_recv() {
                job();
            }
            linux::after_poll(&pollfds[1..]);
            crate::answer_callbacks();
        }
    }
}

pub(crate) use platform::{is_main_thread, run, wake};
