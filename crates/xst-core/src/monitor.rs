//! One sampler per visible panel. Only the most recent complete frame crosses into the UI.
#[cfg(windows)]
mod windows;
use crate::sftp::{XSftpCancel, ssh_command};
use serde::Serialize;
use std::{
    ffi::{CStr, CString, c_char},
    io::{self, BufRead, BufReader, Read, Write},
    process::{Command, Stdio},
    ptr,
    sync::{Arc, Mutex, mpsc},
    time::{Duration, Instant},
};
use sysinfo::{Disks, Networks, System};

#[derive(Default, Serialize)]
struct Disk {
    path: String,
    total: u64,
    free: u64,
}

#[derive(Default, Serialize)]
struct Sample {
    name: String,
    system: String,
    arch: String,
    model: String,
    cores: u32,
    uptime: u64,
    cpu: Option<f64>,
    temperature: Option<f32>,
    load: Option<[f64; 3]>,
    memory: u64,
    available: u64,
    swap: u64,
    swap_free: u64,
    disks: Vec<Disk>,
    addresses: Vec<String>,
    network: Option<[u64; 2]>,
    io: Option<[u64; 2]>,
}
#[derive(Default)]
struct Delta {
    previous: Option<(Instant, [u64; 2])>,
}
impl Delta {
    fn rates(&mut self, now: Instant, values: [u64; 2]) -> Option<[u64; 2]> {
        let (time, old) = self.previous.replace((now, values))?;
        let elapsed = now.duration_since(time).as_secs_f64();
        if elapsed < 0.1 || values[0] < old[0] || values[1] < old[1] {
            return None;
        }
        Some([0, 1].map(|i| ((values[i] - old[i]) as f64 / elapsed).round() as u64))
    }
}

type Latest = Arc<Mutex<Option<CString>>>;
fn publish(slot: &Latest, sample: &mut Sample) {
    sample.disks.sort_by(|a, b| a.path.cmp(&b.path));
    sample.addresses.sort();
    sample.addresses.dedup();
    let data = serde_json::to_vec(&sample).expect("serializable metrics");
    *slot.lock().unwrap() = Some(CString::new(data).unwrap());
}

fn valid_temperature(n: f32) -> bool {
    n.is_finite() && n > 0.0 && n <= 150.0
}

#[cfg(any(target_os = "macos", test))]
fn cpu_sensor(label: &str) -> bool {
    [
        "eACC MTR Temp Sensor",
        "pACC MTR Temp Sensor",
        "CPU Core",
        "CPU Die",
        "CPU Package",
        "PECI CPU",
    ]
    .iter()
    .any(|name| label.starts_with(name))
}

fn local(slot: &Latest, stop: mpsc::Receiver<()>) {
    let mut system = System::new();
    system.refresh_cpu_usage();
    #[cfg(windows)]
    let sensors = windows::Sensors::open();
    let mut disks = Disks::new();
    let mut interfaces = Networks::new();
    #[cfg(target_os = "macos")]
    // The macOS HID service handles are only valid while the owning client lives.
    let mut sensors = sysinfo::Components::new_with_refreshed_list();
    let mut net = Delta::default();
    let mut io = Delta::default();
    let mut sample = Sample {
        name: System::host_name().unwrap_or_default(),
        system: System::long_os_version().unwrap_or_default(),
        arch: System::cpu_arch(),
        cores: system.cpus().len() as u32,
        model: system
            .cpus()
            .first()
            .map(|c| c.brand().to_owned())
            .unwrap_or_default(),
        ..Sample::default()
    };
    let mut first = true;
    loop {
        if !first {
            system.refresh_cpu_usage();
            sample.cpu = Some(system.global_cpu_usage().clamp(0., 100.) as f64);
        }
        #[cfg(target_os = "macos")]
        {
            sample.temperature = sensors
                .list_mut()
                .iter_mut()
                .filter(|c| cpu_sensor(c.label()))
                .filter_map(|c| {
                    if !first {
                        c.refresh();
                    }
                    c.temperature().filter(|n| valid_temperature(*n))
                })
                .reduce(f32::max);
        }
        #[cfg(windows)]
        {
            sample.temperature = sensors.as_ref().and_then(windows::Sensors::peak);
        }
        first = false;
        system.refresh_memory();
        sample.uptime = System::uptime();
        sample.memory = system.total_memory();
        sample.available = system.available_memory();
        sample.swap = system.total_swap();
        sample.swap_free = system.free_swap();
        #[cfg(unix)]
        {
            let avg = System::load_average();
            sample.load = Some([avg.one, avg.five, avg.fifteen]);
        }
        interfaces.refresh(true);
        let mut traffic = [0u64; 2];
        sample.addresses.clear();
        for (name, nic) in &interfaces {
            if name == "lo" || name == "lo0" || name.starts_with("Loopback") {
                continue;
            }
            traffic[0] = traffic[0].saturating_add(nic.total_received());
            traffic[1] = traffic[1].saturating_add(nic.total_transmitted());
            for ip in nic.ip_networks() {
                if !ip.addr.is_loopback() && ip.addr.is_ipv4() {
                    sample.addresses.push(format!("{name}  {}", ip.addr));
                }
            }
        }
        sample.network = net.rates(Instant::now(), traffic);
        disks.refresh(true);
        let mut bytes = [0u64; 2];
        sample.disks.clear();
        for disk in &disks {
            let path = disk.mount_point();
            if disk.total_space() == 0 || path.starts_with("/System/Volumes") {
                continue;
            }
            let usage = disk.usage();
            bytes[0] = bytes[0].saturating_add(usage.total_read_bytes);
            bytes[1] = bytes[1].saturating_add(usage.total_written_bytes);
            sample.disks.push(Disk {
                path: path.to_string_lossy().into_owned(),
                total: disk.total_space(),
                free: disk.available_space(),
            });
        }
        sample.io = io.rates(Instant::now(), bytes).filter(|_| bytes != [0, 0]);
        publish(slot, &mut sample);
        if !matches!(
            stop.recv_timeout(Duration::from_secs(2)),
            Err(mpsc::RecvTimeoutError::Timeout)
        ) {
            break;
        }
    }
}

#[derive(Default)]
struct Remote {
    ticks: Option<(u64, u64)>,
    net: Delta,
    disk: Delta,
}
impl Remote {
    fn frame(&mut self, source: &str, now: Instant) -> Option<Sample> {
        let mut lines = source.lines();
        let mut fields = lines.next()?.split('\t');
        if fields.next()? != "xst-start" {
            return None;
        }
        let mut s = Sample {
            name: fields.next()?.into(),
            system: fields.next()?.into(),
            arch: fields.next()?.into(),
            cores: fields.next()?.parse().ok()?,
            model: fields.next()?.into(),
            ..Sample::default()
        };
        for line in lines {
            let mut values = line.split_ascii_whitespace();
            let key = values.next()?;
            let mut number = || values.next()?.parse::<u64>().ok();
            match key {
                "temp" => {
                    s.temperature = values
                        .next()
                        .and_then(|v| v.parse().ok())
                        .filter(|n| valid_temperature(*n))
                }
                "up" => s.uptime = number()?,
                "mem" => {
                    s.memory = number()?;
                    s.available = number()?;
                    s.swap = number()?;
                    s.swap_free = number()?;
                }
                "ticks" => {
                    let (total, idle) = (number()?, number()?);
                    if let Some((old, wait)) = self.ticks.replace((total, idle))
                        && total > old
                        && idle >= wait
                    {
                        let elapsed = total - old;
                        // Subtract integer counters before converting sub-percent loads to floats.
                        s.cpu = elapsed
                            .checked_sub(idle - wait)
                            .map(|busy| busy as f64 * 100. / elapsed as f64);
                    }
                }
                "cpu" => s.cpu = Some(number()?.min(100) as f64),
                "net" => s.network = self.net.rates(now, [number()?, number()?]),
                "io" => s.io = self.disk.rates(now, [number()?, number()?]),
                "addr" => s.addresses.push(line.strip_prefix("addr ")?.to_string()),
                "disk" => {
                    let (total, free) = (number()?, number()?);
                    if total > 0 {
                        s.disks.push(Disk {
                            total,
                            free,
                            path: values.collect::<Vec<_>>().join(" "),
                        });
                    }
                }
                "load" => {
                    let mut v =
                        values.filter_map(|n| n.parse::<f64>().ok().filter(|v| v.is_finite()));
                    s.load = Some([v.next()?, v.next()?, v.next()?]);
                }
                _ => return None,
            }
        }
        (s.memory > 0 && s.available <= s.memory && s.cores > 0).then_some(s)
    }
}

fn remote(mut cmd: Command, slot: &Latest, token: &XSftpCancel) -> io::Result<()> {
    let mut child = cmd
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()?;
    let mut input = child.stdin.take().unwrap();
    let mut output = BufReader::new(child.stdout.take().unwrap());
    token.attach(child)?;
    input.write_all(include_bytes!("monitor.sh"))?;
    drop(input);
    let mut stats = Remote::default();
    loop {
        let mut frame = String::new();
        loop {
            let start = frame.len();
            let count = (&mut output)
                .take(65536 - frame.len() as u64)
                .read_line(&mut frame)?;
            if count == 0 || frame.len() >= 65536 {
                return Err(io::Error::other("monitor stream ended"));
            }
            if frame[start..].trim_end() == "xst-end" {
                frame.truncate(start);
                break;
            }
        }
        let start = frame
            .find("xst-start\t")
            .ok_or_else(|| io::Error::other("unsupported host"))?;
        let mut sample = stats
            .frame(&frame[start..], Instant::now())
            .ok_or_else(|| io::Error::other("invalid sample"))?;
        publish(slot, &mut sample);
    }
}

pub struct XMonitor {
    slot: Latest,
    token: XSftpCancel,
    _stop: mpsc::Sender<()>,
    current: Option<CString>,
}
#[unsafe(no_mangle)]
extern "C" fn xst_monitor_open(
    host: *const c_char,
    port: u16,
    identity: *const c_char,
    control: *const c_char,
    password: *const c_char,
    proxy: *const c_char,
) -> *mut XMonitor {
    fn arg(p: *const c_char) -> Option<String> {
        if p.is_null() {
            return Some(String::new());
        }
        unsafe { CStr::from_ptr(p) }
            .to_str()
            .ok()
            .map(str::to_owned)
    }
    let [
        Some(host),
        Some(identity),
        Some(control),
        Some(password),
        Some(proxy),
    ] = [host, identity, control, password, proxy].map(arg)
    else {
        return ptr::null_mut();
    };
    let cmd = if host.is_empty() {
        None
    } else {
        #[cfg(unix)]
        if control.is_empty() {
            return ptr::null_mut();
        }
        let Ok(mut cmd) = ssh_command(&host, port, &identity, &control, &password, &proxy) else {
            return ptr::null_mut();
        };
        cmd.args(["--", &host, "sh -s"]);
        Some(cmd)
    };
    start_monitor(cmd)
}

#[unsafe(no_mangle)]
extern "C" fn xst_monitor_open_login(
    login: *const crate::sftp::Login,
    directory: *const c_char,
    interactive: bool,
) -> *mut XMonitor {
    let Some(login) = (unsafe { login.as_ref() }) else {
        return ptr::null_mut();
    };
    let directory = (!directory.is_null()).then(|| unsafe { CStr::from_ptr(directory) });
    let Ok((mut cmd, host)) = login.command(directory) else {
        return ptr::null_mut();
    };
    // Following focus must never interrupt a shell password prompt.
    if interactive {
        cmd.env("XST_MONITOR_ASKPASS", "1");
    } else {
        cmd.arg("-oBatchMode=yes");
    }
    cmd.args(["--", host, "sh -s"]);
    start_monitor(Some(cmd))
}

fn start_monitor(cmd: Option<Command>) -> *mut XMonitor {
    let (send, recv) = mpsc::channel();
    let slot = Latest::default();
    let token = XSftpCancel::default();
    let monitor = XMonitor {
        slot: slot.clone(),
        token: token.clone(),
        _stop: send,
        current: None,
    };
    let worker = std::thread::Builder::new()
        .name("xst-monitor".into())
        .spawn(move || {
            if let Some(cmd) = cmd {
                let _result = remote(cmd, &slot, &token);
                token.reap();
                *slot.lock().unwrap() = Some(CString::new("{}").unwrap());
            } else {
                local(&slot, recv);
            }
        });
    if worker.is_err() {
        return ptr::null_mut();
    }
    Box::into_raw(Box::new(monitor))
}

#[unsafe(no_mangle)]
extern "C" fn xst_monitor_read(m: *mut XMonitor) -> *const c_char {
    let Some(m) = (unsafe { m.as_mut() }) else {
        return ptr::null();
    };
    m.current = m.slot.lock().unwrap().take();
    m.current.as_ref().map_or(ptr::null(), |s| s.as_ptr())
}
#[unsafe(no_mangle)]
extern "C" fn xst_monitor_close(m: *mut XMonitor) {
    if !m.is_null() {
        let m = unsafe { Box::from_raw(m) };
        m.token.cancel();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn cpu_sensors_exclude_non_cpu_readings() {
        assert!(cpu_sensor("pACC MTR Temp Sensor4") && cpu_sensor("eACC MTR Temp Sensor0"));
        for label in [
            "GPU MTR Temp Sensor1",
            "gas gauge battery",
            "SOC MTR Temp Sensor1",
            "CPU Proximity",
            "Computer",
        ] {
            assert!(!cpu_sensor(label));
        }
        assert!(!valid_temperature(0.) && !valid_temperature(f32::NAN));
    }
    #[test]
    fn remote_temperature_is_optional_and_does_not_persist() {
        let now = Instant::now();
        let mut stream = Remote::default();
        let frame = "xst-start\tdev\tLinux\tx86_64\t8\tCPU\nmem 1024 256 0 0\n";
        for (line, temperature) in [
            ("temp 64.5", Some(64.5)),
            ("", None),
            ("temp -4", None),
            ("temp 64000", None),
            ("temp NaN", None),
        ] {
            assert_eq!(
                stream
                    .frame(&format!("{frame}{line}"), now)
                    .unwrap()
                    .temperature,
                temperature
            );
        }
    }
    #[test]
    fn low_linux_cpu_usage_preserves_fractional_ticks() {
        let mut stats = Remote::default();
        let mut read = |total: u64, idle: u64| {
            let data = format!(
                "xst-start\tdev\tLinux\tx86_64\t4\tCPU\nmem 1024 128 0 0\nticks {total} {idle}\n"
            );
            stats.frame(&data, Instant::now()).unwrap().cpu
        };
        assert_eq!(read(3400000000, 3300000000), None);
        assert_eq!(read(3400001000, 3300000998), Some(0.2));
        assert_eq!(read(3400002000, 3300001997), Some(0.1));
        assert_eq!(read(3400003000, 3300002997), Some(0.0));
        assert_eq!(read(3400004000, 3300004000), None);
    }

    #[test]
    fn remote_deltas_and_mounts() {
        let mut stats = Remote::default();
        let now = Instant::now();
        let data = "xst-start\tdev\tLinux\tx86_64\t4\tCPU\nmem 1024 128 0 0\nnet 12 14\nticks 100 30\ndisk 300 40 /data dir\n";
        let a = stats.frame(data, now).unwrap();
        assert!(a.cpu.is_none() && a.network.is_none());
        let b = stats
            .frame(
                &data.replace("12 14", "42 29").replace("100 30", "200 65"),
                now + Duration::from_secs(3),
            )
            .unwrap();
        assert_eq!(b.network, Some([10, 5]));
        assert_eq!(b.cpu, Some(65.));
        assert_eq!(b.disks[0].path, "/data dir");
        assert!(
            stats
                .frame(data, now + Duration::from_secs(6))
                .unwrap()
                .network
                .is_none()
        );
        assert!(stats.frame("garbage", now).is_none());
    }
}
