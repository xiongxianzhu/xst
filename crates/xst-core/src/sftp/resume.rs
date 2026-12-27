//! Retry records contain no hostnames, paths or credentials. Only a failed
//! single-file operation can hand its random staging name to a later attempt.
use super::*;
use std::collections::VecDeque;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io::{Seek, SeekFrom};

pub(super) fn regular(meta: &fs::Metadata) -> bool {
    #[cfg(windows)]
    if std::os::windows::fs::MetadataExt::file_attributes(meta) & 0x400 != 0 {
        return false;
    }
    meta.is_file() && !meta.is_symlink()
}

pub(super) fn fingerprint(value: impl Hash) -> u64 {
    let mut hash = DefaultHasher::new();
    value.hash(&mut hash);
    hash.finish()
}

struct Retry {
    record: Option<PathBuf>,
    token: u64,
    stamp: u64,
    offset: u64,
}

pub(super) fn cache_root() -> Option<PathBuf> {
    std::env::var_os("XST_CONFIG_DIR")
        .map(PathBuf::from)
        .or_else(|| std::env::home_dir().map(|home| home.join(".cache").join("xst")))
}

impl Retry {
    fn new(root: Option<&Path>, key: impl Hash, stamp: u64) -> Self {
        let record = root.map(|dir| {
            dir.join("sftp")
                .join(format!("{:016x}.retry", fingerprint(key)))
        });
        let mut retry = Self {
            record,
            stamp,
            token: RandomState::new().hash_one(stamp),
            offset: 0,
        };
        if let Some(path) = &retry.record {
            // Claim by renaming. Concurrent transfers must never share a payload.
            let claim = path.with_extension(format!("{:016x}", retry.token));
            if fs::symlink_metadata(path).is_ok_and(|m| regular(&m))
                && publish_exclusive(path, &claim).is_ok()
            {
                if fs::symlink_metadata(&claim).is_ok_and(|m| regular(&m) && m.len() == 24)
                    && let Ok(data) = fs::read(&claim)
                    && data.len() == 24
                {
                    retry.token = u64::from_le_bytes(data[..8].try_into().unwrap());
                    retry.offset = u64::from_le_bytes(data[8..16].try_into().unwrap());
                    retry.stamp = u64::from_le_bytes(data[16..].try_into().unwrap());
                }
                let _ = fs::remove_file(claim);
            }
        }
        retry
    }

    fn save(&self) -> io::Result<()> {
        let path = self
            .record
            .as_ref()
            .ok_or_else(|| invalid("No retry directory"))?;
        fs::create_dir_all(path.parent().unwrap())?;
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        options.mode(0o600);
        let temp = path.with_extension(format!("{:016x}.tmp", self.token));
        let mut f = options.open(&temp)?;
        let result = (|| {
            f.write_all(&self.token.to_le_bytes())?;
            f.write_all(&self.offset.to_le_bytes())?;
            f.write_all(&self.stamp.to_le_bytes())?;
            drop(f);
            publish_exclusive(&temp, path)
        })();
        if result.is_err() {
            let _ = fs::remove_file(temp);
        }
        result
    }

    fn reset(&mut self, stamp: u64) {
        self.token = RandomState::new().hash_one(self.token);
        self.offset = 0;
        self.stamp = stamp;
    }
}

fn upload_path(remote: &str, token: u64) -> String {
    let parent = &remote[..remote.rfind('/').map_or(0, |at| at + 1)];
    format!("{parent}.xst-upload-{token:016x}")
}

fn complete(offset: u64, size: u64) -> io::Result<()> {
    if offset != size {
        return Err(invalid("File size changed during SFTP transfer"));
    }
    Ok(())
}

// One transport, bounded in both directions. Replies can arrive out of
// order, but the local file and retry offset advance only through a
// contiguous prefix of successful requests.
const WINDOW: usize = 8;

enum Transfer<'a> {
    Download(&'a mut File),
    Upload(&'a mut File),
}

struct Chunk {
    id: u32,
    len: usize,
    response: Option<Response>,
}

fn receive(reader: &mut Reader, pending: &mut VecDeque<Chunk>) -> io::Result<(usize, Response)> {
    loop {
        if let Some(response) = pending[0].response.take() {
            let first = pending.pop_front().unwrap();
            return Ok((first.len, response));
        }
        let response = Response(reader.read_packet()?);
        let slot = pending
            .iter_mut()
            .find(|chunk| chunk.id == response.id() && chunk.response.is_none())
            .ok_or_else(|| invalid("Unknown or duplicate SFTP response ID"))?;
        slot.response = Some(response);
    }
}

fn read_request(offset: u64, len: usize) -> [u8; 12] {
    let mut tail = [0; 12];
    tail[..8].copy_from_slice(&offset.to_be_bytes());
    tail[8..].copy_from_slice(&(len as u32).to_be_bytes());
    tail
}

impl Response {
    fn data(&self, limit: usize) -> io::Result<&[u8]> {
        if self.kind() == STATUS && self.status()? == 1 {
            return Ok(&[]);
        }
        let data = bytes(&mut self.expect(DATA)?)?;
        if data.is_empty() || data.len() > limit {
            return Err(invalid("Invalid SFTP read length"));
        }
        Ok(data)
    }
}

impl XSftp {
    fn block(&mut self, h: &[u8], offset: u64, limit: usize) -> io::Result<Vec<u8>> {
        let r = self.request(READ, &[h], &read_request(offset, limit))?;
        Ok(r.data(limit)?.to_vec())
    }

    fn transfer(
        &mut self,
        h: &[u8],
        mut file: Transfer<'_>,
        offset: &mut u64,
        size: u64,
        path: &str,
    ) -> io::Result<()> {
        let progress = self.progress;
        let input = &mut self.input;
        let transport = &self.transport;
        let reader = &mut self.reader;
        let sequence = &mut self.sequence;
        // Writing large blocks synchronously before reading replies could fill
        // both SSH pipes. Only multi-block transfers need a second thread.
        std::thread::scope(|scope| {
            let (send, packets) = mpsc::sync_channel::<Vec<u8>>(WINDOW);
            let writer = std::thread::Builder::new().spawn_scoped(scope, move || {
                for packet in packets {
                    if let Err(e) = write_packet(input, &packet) {
                        transport.cancel();
                        return Err(e);
                    }
                }
                Ok(())
            })?;
            let mut pending = VecDeque::with_capacity(WINDOW);
            let mut receive_next = |pending: &mut VecDeque<Chunk>| {
                receive(reader, pending).inspect_err(|_| {
                    // Framing and ID errors make the outstanding count unreliable.
                    // Waiting for a missing response here could block forever.
                    pending.clear();
                    transport.cancel();
                })
            };
            let mut queue = |pos: u64, len: usize, data: Option<&[u8]>| {
                let packet = match data {
                    None => request_packet(sequence, READ, &[h], &read_request(pos, len)),
                    Some(data) => {
                        let mut p = request_packet(sequence, WRITE, &[h], &pos.to_be_bytes());
                        string(&mut p, data);
                        p
                    }
                };
                if send.send(packet).is_err() {
                    // The writer already cancelled SSH. Collect earlier ACKs
                    // before the reader encounters the broken pipe.
                    transport.cancel();
                }
                Chunk {
                    id: *sequence,
                    len,
                    response: None,
                }
            };
            let mut next = *offset;
            let mut buf = [0; CHUNK];
            let result = (|| {
                while *offset < size {
                    while pending.len() < WINDOW && next < size {
                        let len = (size - next).min(CHUNK as u64) as usize;
                        let data = match &mut file {
                            Transfer::Download(_) => None,
                            Transfer::Upload(input) => {
                                input.read_exact(&mut buf[..len])?;
                                Some(&buf[..len])
                            }
                        };
                        pending.push_back(queue(next, len, data));
                        next += len as u64;
                    }
                    let (len, response) = receive_next(&mut pending)?;
                    match &mut file {
                        Transfer::Upload(_) => {
                            response.ok()?;
                            *offset += len as u64;
                        }
                        Transfer::Download(out) => {
                            let data = response.data(len)?;
                            if data.is_empty() {
                                return Err(invalid("Unexpected end of SFTP source"));
                            }
                            out.write_all(data)?;
                            *offset += data.len() as u64;
                            if data.len() < len {
                                pending.push_front(queue(*offset, len - data.len(), None));
                            }
                        }
                    }
                    report(progress, path, *offset, Some(size));
                }
                Ok(())
            })();
            // A remote status or local I/O error must not leave queued replies
            // for CLOSE or for the next operation on this connection.
            drop(send);
            while !pending.is_empty() {
                if let Err(e) = receive_next(&mut pending) {
                    return result.and(Err(e));
                }
            }
            let sent = writer
                .join()
                .map_err(|_| Error::other("SFTP writer stopped"))?;
            result.and(sent)
        })
    }

    pub(super) fn read_chunks(
        &mut self,
        h: &[u8],
        out: &mut File,
        offset: &mut u64,
        size: Option<u64>,
        path: &str,
    ) -> io::Result<()> {
        report(self.progress, path, *offset, size);
        if let Some(n) = size
            && n.saturating_sub(*offset) > CHUNK as u64
        {
            self.transfer(h, Transfer::Download(out), offset, n, path)?;
        }
        // Unknown sizes and small files stay serial. Always verify EOF.
        loop {
            let data = self.block(h, *offset, CHUNK)?;
            if data.is_empty() {
                break;
            }
            if size.is_some_and(|n| data.len() as u64 > n.saturating_sub(*offset)) {
                return Err(invalid("SFTP source grew during transfer"));
            }
            out.write_all(&data)?;
            *offset += data.len() as u64;
            report(self.progress, path, *offset, size);
        }
        if let Some(n) = size {
            complete(*offset, n)?;
        }
        Ok(())
    }

    pub(super) fn write_chunks(
        &mut self,
        h: &[u8],
        input: &mut File,
        offset: &mut u64,
        size: u64,
        path: &str,
    ) -> io::Result<()> {
        report(self.progress, path, *offset, Some(size));
        if size.saturating_sub(*offset) > CHUNK as u64 {
            self.transfer(h, Transfer::Upload(input), offset, size, path)?;
        }
        let mut buf = [0; CHUNK];
        loop {
            let n = input.read(&mut buf)?;
            if n == 0 {
                break;
            }
            if n as u64 > size.saturating_sub(*offset) {
                return Err(invalid("Upload source grew during transfer"));
            }
            let mut data = offset.to_be_bytes().to_vec();
            string(&mut data, &buf[..n]);
            self.request(WRITE, &[h], &data)?.ok()?;
            *offset += n as u64;
            report(self.progress, path, *offset, Some(size));
        }
        complete(*offset, size)
    }

    // SFTP v3 has no portable checksum request. Bound the network cost even
    // for multi-GB files, checking overlap as well as the source version.
    fn matches_prefix(&mut self, remote: &str, local: &mut File, offset: u64) -> io::Result<bool> {
        self.with_handle(OPEN, remote, &[0, 0, 0, 1, 0, 0, 0, 0], |c, h| {
            let mut buf = [0; 4096];
            let last = offset.saturating_sub(buf.len() as u64);
            let mut end = 0;
            for start in [0, last / 2, last] {
                let mut pos = start.max(end);
                end = offset.min(start + buf.len() as u64);
                local.seek(SeekFrom::Start(pos))?;
                while pos < end {
                    let data = c.block(h, pos, (end - pos) as usize)?;
                    if data.is_empty() {
                        return Ok(false);
                    }
                    local.read_exact(&mut buf[..data.len()])?;
                    if buf[..data.len()] != data {
                        return Ok(false);
                    }
                    pos += data.len() as u64;
                }
            }
            Ok(true)
        })
    }

    pub(super) fn send_file(&mut self, local: &Path, remote: &str) -> io::Result<()> {
        let mut input = File::open(local)?;
        let meta = input.metadata()?;
        let stamp = fingerprint((meta.len(), meta.modified()?));
        let mut retry = Retry::new(
            self.retry_root.as_deref(),
            (&self.endpoint, local.canonicalize()?, remote, "upload"),
            stamp,
        );
        if retry.offset > 0 {
            let dir = upload_path(remote, retry.token);
            let path = join(&dir, "payload");
            let check = (|| -> io::Result<bool> {
                if self.stat(&dir)?.kind != DIR {
                    return Ok(false);
                }
                let part = self.stat(&path)?;
                if part.kind != FILE || !part.has_size {
                    return Ok(false);
                }
                if retry.stamp == stamp
                    && part.size >= retry.offset
                    && part.size <= meta.len()
                    // Later writes may have succeeded past an unacknowledged
                    // gap. Overwrite everything beyond the confirmed prefix.
                    && self.matches_prefix(&path, &mut input, retry.offset)?
                {
                    return Ok(true);
                }
                let _ = self.request(REMOVE, &[path.as_bytes()], &[]);
                let _ = self.request(RMDIR, &[dir.as_bytes()], &[]);
                Ok(false)
            })();
            match check {
                Ok(true) => {}
                Err(e) if e.kind() != ErrorKind::NotFound => {
                    let _ = retry.save();
                    return Err(e);
                }
                _ => retry.reset(stamp),
            }
        }
        let dir = upload_path(remote, retry.token);
        let temp = join(&dir, "payload");
        input.seek(SeekFrom::Start(retry.offset))?;
        let mut flags = 2u32;
        if retry.offset == 0 {
            self.mkdir(&dir)?;
            flags |= 0x08 | 0x20;
        }
        let mut tail = flags.to_be_bytes().to_vec();
        tail.extend(mode_attrs(0o600));
        let mut opened = false;
        let result = self
            .with_handle(OPEN, &temp, &tail, |c, h| {
                opened = true;
                c.write_chunks(
                    h,
                    &mut input,
                    &mut retry.offset,
                    meta.len(),
                    &local.to_string_lossy(),
                )?;
                if input.metadata()?.modified()? != meta.modified()? {
                    return Err(invalid("Upload source changed"));
                }
                #[cfg(unix)]
                c.request(FSETSTAT, &[h], &mode_attrs(meta.permissions().mode()))?
                    .ok()?;
                Ok(())
            })
            .and_then(|()| {
                let part = self.stat(&temp)?;
                if part.kind != FILE || !part.has_size {
                    return Err(invalid("Invalid upload staging file"));
                }
                complete(part.size, meta.len())?;
                self.rename(&temp, remote)
            });
        if let Err(e) = &result {
            if retry.offset > 0 && e.kind() != ErrorKind::AlreadyExists && retry.save().is_ok() {
                return result;
            }
            if opened {
                let _ = self.request(REMOVE, &[temp.as_bytes()], &[]);
            }
        }
        let _ = self.request(RMDIR, &[dir.as_bytes()], &[]);
        result
    }

    pub(super) fn receive_file(
        &mut self,
        remote: &str,
        target: &Path,
        source: Attributes,
    ) -> io::Result<()> {
        let stamp = fingerprint((source.size, source.modified));
        let mut retry = Retry::new(
            self.retry_root.as_deref(),
            (&self.endpoint, target, remote, "download"),
            stamp,
        );
        let stage = |token: u64| target.with_file_name(format!(".xst-download-{token:016x}"));
        let mut file = None;
        if retry.offset > 0 {
            let dir = stage(retry.token);
            let path = dir.join("payload");
            let check = (|| -> io::Result<bool> {
                let parent = fs::symlink_metadata(&dir)?;
                #[cfg(windows)]
                if std::os::windows::fs::MetadataExt::file_attributes(&parent) & 0x400 != 0 {
                    return Ok(false);
                }
                if !parent.is_dir() || parent.is_symlink() {
                    return Ok(false);
                }
                let part = fs::symlink_metadata(&path)?;
                #[cfg(unix)]
                if std::os::unix::fs::MetadataExt::nlink(&part) != 1 {
                    return Ok(false);
                }
                if !regular(&part) {
                    return Ok(false);
                }
                if fingerprint((stamp, part.modified()?)) == retry.stamp
                    && part.len() == retry.offset
                    && retry.offset <= source.size
                {
                    let mut f = OpenOptions::new().read(true).write(true).open(&path)?;
                    if self.matches_prefix(remote, &mut f, retry.offset)? {
                        file = Some(f);
                        return Ok(true);
                    }
                }
                let _ = fs::remove_file(&path);
                let _ = fs::remove_dir(&dir);
                Ok(false)
            })();
            match check {
                Ok(true) => {}
                Err(e) if e.kind() != ErrorKind::NotFound => {
                    let _ = retry.save();
                    return Err(e);
                }
                _ => retry.reset(stamp),
            }
        }
        let dir = stage(retry.token);
        let path = dir.join("payload");
        let mut out = if let Some(f) = file {
            f
        } else {
            private_directory(&dir)?;
            let mut opts = OpenOptions::new();
            opts.write(true).create_new(true);
            #[cfg(unix)]
            opts.mode(0o600);
            opts.open(&path).inspect_err(|_| {
                let _ = fs::remove_dir(&dir);
            })?
        };
        let result = (|| {
            out.seek(SeekFrom::Start(retry.offset))?;
            self.with_handle(OPEN, remote, &[0, 0, 0, 1, 0, 0, 0, 0], |c, h| {
                c.read_chunks(h, &mut out, &mut retry.offset, Some(source.size), remote)
            })?;
            out.flush()?;
            let after = self.stat(remote)?;
            if after.kind != FILE || after.size != source.size || after.modified != source.modified
            {
                return Err(invalid("Download source changed"));
            }
            #[cfg(unix)]
            out.set_permissions(fs::Permissions::from_mode(source.mode))?;
            Ok(())
        })();
        drop(out);
        if result.is_err()
            && retry.offset > 0
            && let Ok(modified) = fs::symlink_metadata(&path).and_then(|m| m.modified())
        {
            retry.stamp = fingerprint((stamp, modified));
            if retry.save().is_ok() {
                return result;
            }
        }
        let result = result.and_then(|()| publish_exclusive(&path, target));
        if result.is_err() {
            let _ = fs::remove_file(&path);
        }
        let _ = fs::remove_dir(dir);
        result
    }
}
