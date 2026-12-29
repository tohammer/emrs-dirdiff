//! The `user.` extended attributes of a file that a copy overwrites (ADR
//! 0005). Linux only; elsewhere there is nothing to do.

use emrs::Error;
use std::path::Path;
#[cfg(target_os = "linux")]
use std::{
    ffi::OsString,
    fs::{File, Permissions},
    io,
    os::unix::ffi::OsStrExt,
    os::unix::fs::{OpenOptionsExt, PermissionsExt},
};
#[cfg(target_os = "linux")]
use xattr::FileExt;

/// Set the `user.` attributes of the file `old` on the regular file `new`,
/// which keeps its mode and time.
#[cfg(target_os = "linux")]
pub fn keep(old: &Path, new: &Path) -> Result<(), Error> {
    let values = read(old)?;
    if values.is_empty() { Ok(()) } else { write(new, &values) }
}

#[cfg(not(target_os = "linux"))]
pub fn keep(_old: &Path, _new: &Path) -> Result<(), Error> {
    Ok(())
}

/// The `user.` attributes of `file`, not of what a link points to; none
/// where its file system has no extended attributes.
#[cfg(target_os = "linux")]
fn read(file: &Path) -> Result<Vec<(OsString, Vec<u8>)>, Error> {
    let none = |error: &io::Error| error.raw_os_error() == Some(libc::ENOTSUP);
    let names = match xattr::list(file) {
        Ok(names) => names,
        Err(error) if none(&error) => return Ok(Vec::new()),
        Err(error) => return Err(Error::new(format!("cannot read them: {error}"))),
    };
    let mut values = Vec::new();
    for name in names.filter(|name| name.as_bytes().starts_with(b"user.")) {
        match xattr::get(file, &name) {
            Ok(Some(value)) => values.push((name, value)),
            // Removed since it was listed.
            Ok(None) => {}
            Err(error) if none(&error) => {}
            Err(error) => return Err(Error::new(format!("cannot read {}: {error}", name.to_string_lossy()))),
        }
    }
    Ok(values)
}

/// Set `values` on `path`. All is done through one open file, so the mode is
/// put back also when the file is renamed meanwhile.
#[cfg(target_os = "linux")]
fn write(path: &Path, values: &[(OsString, Vec<u8>)]) -> Result<(), Error> {
    let failed = |error: io::Error| Error::new(format!("cannot set them: {error}"));
    let file =
        File::options().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK).open(path).map_err(failed)?;
    let metadata = file.metadata().map_err(failed)?;
    if !metadata.is_file() {
        return Err(Error::new("not a regular file"));
    }
    let set = || values.iter().try_for_each(|(name, value)| file.set_xattr(name, value));
    let mode = metadata.permissions().mode() & 0o7777;
    match set() {
        // Setting them needs write permission, also for the owner. A chmod
        // could drop the set-group-ID bit, so such a file stays as it is.
        Err(error) if error.kind() == io::ErrorKind::PermissionDenied && mode & 0o2200 == 0 => {
            file.set_permissions(Permissions::from_mode(0o600)).map_err(failed)?;
            let result = set();
            file.set_permissions(metadata.permissions()).map_err(failed)?;
            result.map_err(failed)
        }
        result => result.map_err(failed),
    }
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;
    use std::ffi::OsStr;
    use std::fs;
    use std::os::unix::ffi::OsStrExt;
    use std::os::unix::fs::{PermissionsExt, symlink};
    use std::path::PathBuf;
    use tempfile::TempDir;

    /// A directory with the files `old` and `new`, or `None` where its file
    /// system has no `user.` attributes.
    fn files() -> Option<(TempDir, PathBuf, PathBuf)> {
        let tmp = TempDir::new().unwrap();
        let (old, new) = (tmp.path().join("old"), tmp.path().join("new"));
        fs::write(&old, "old").unwrap();
        fs::write(&new, "new").unwrap();
        if let Err(error) = xattr::set(&old, "user.probe", b"1") {
            eprintln!("skipped: no user.* attributes in {}: {error}", tmp.path().display());
            return None;
        }
        xattr::remove(&old, "user.probe").unwrap();
        Some((tmp, old, new))
    }

    fn get(file: &Path, name: &str) -> Option<Vec<u8>> {
        xattr::get(file, name).unwrap()
    }

    fn mode(file: &Path) -> u32 {
        fs::metadata(file).unwrap().permissions().mode() & 0o7777
    }

    fn chmod(file: &Path, mode: u32) {
        fs::set_permissions(file, fs::Permissions::from_mode(mode)).unwrap();
    }

    #[test]
    fn sets_the_user_attributes_of_the_old_file() {
        let Some((_tmp, old, new)) = files() else { return };
        xattr::set(&old, "user.one", b"1").unwrap();
        xattr::set(&old, "user.two", b"\0\xff").unwrap();
        xattr::set(&new, "user.other", b"stays").unwrap();
        keep(&old, &new).unwrap();
        assert_eq!(get(&new, "user.one"), Some(b"1".to_vec()));
        assert_eq!(get(&new, "user.two"), Some(b"\0\xff".to_vec()));
        assert_eq!(get(&new, "user.other"), Some(b"stays".to_vec()));
    }

    #[test]
    fn a_read_only_file_keeps_its_mode_and_time() {
        let Some((_tmp, old, new)) = files() else { return };
        xattr::set(&old, "user.one", b"1").unwrap();
        for wanted in [0o444, 0o555, 0o4444] {
            chmod(&new, wanted);
            let time = fs::metadata(&new).unwrap().modified().unwrap();
            keep(&old, &new).unwrap();
            assert_eq!(get(&new, "user.one"), Some(b"1".to_vec()), "{wanted:o}");
            assert_eq!(mode(&new), wanted);
            assert_eq!(fs::metadata(&new).unwrap().modified().unwrap(), time);
        }
    }

    #[test]
    fn a_name_that_is_not_utf_8() {
        let Some((tmp, old, _)) = files() else { return };
        let new = tmp.path().join(OsStr::from_bytes(b"x\xff"));
        if fs::write(&new, "new").is_err() {
            return;
        }
        xattr::set(&old, "user.one", b"1").unwrap();
        keep(&old, &new).unwrap();
        assert_eq!(get(&new, "user.one"), Some(b"1".to_vec()));
    }

    #[test]
    fn nothing_to_keep_touches_nothing() {
        let Some((tmp, old, _)) = files() else { return };
        // Neither a target that is not there nor attributes matter then.
        keep(&old, &tmp.path().join("missing")).unwrap();
        keep(Path::new("/proc/version"), &tmp.path().join("missing")).unwrap();
    }

    #[test]
    fn never_writes_through_a_link_or_to_what_is_not_a_file() {
        let Some((tmp, old, new)) = files() else { return };
        xattr::set(&old, "user.one", b"1").unwrap();
        let link = tmp.path().join("link");
        symlink(&new, &link).unwrap();
        assert!(keep(&old, &link).is_err());
        assert_eq!(get(&new, "user.one"), None);
        assert!(keep(&old, tmp.path()).is_err());
        assert_eq!(get(tmp.path(), "user.one"), None);
    }

    #[test]
    fn an_unreadable_old_file_is_an_error_naming_the_attribute() {
        let Some((_tmp, old, new)) = files() else { return };
        xattr::set(&old, "user.one", b"1").unwrap();
        chmod(&old, 0o200);
        if fs::read(&old).is_ok() {
            return; // root reads anything
        }
        let message = keep(&old, &new).unwrap_err().to_string();
        assert!(message.contains("user.one") && message.contains("Permission denied"), "{message}");
    }
}
