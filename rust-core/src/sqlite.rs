//! Safe, read-only, immutable SQLite3 FFI wrapper linked against macOS system `libsqlite3.dylib`.
//!
//! Zero external crates required — macOS ships `libsqlite3` in the base system & SDK.

use std::ffi::{c_char, c_int, c_uchar, c_void, CStr, CString};
use std::path::Path;
use std::ptr;

const SQLITE_OK: c_int = 0;
const SQLITE_ROW: c_int = 100;
const SQLITE_DONE: c_int = 101;

const SQLITE_OPEN_READONLY: c_int = 0x0000_0001;
const SQLITE_OPEN_URI: c_int = 0x0000_0040;
const SQLITE_OPEN_NOMUTEX: c_int = 0x0000_8000;

const SQLITE_INTEGER: c_int = 1;
const SQLITE_FLOAT: c_int = 2;
const SQLITE_TEXT: c_int = 3;
const SQLITE_NULL: c_int = 5;

#[link(name = "sqlite3")]
extern "C" {
    fn sqlite3_open_v2(
        filename: *const c_char,
        pp_db: *mut *mut c_void,
        flags: c_int,
        z_vfs: *const c_char,
    ) -> c_int;
    fn sqlite3_busy_timeout(db: *mut c_void, ms: c_int) -> c_int;
    fn sqlite3_prepare_v2(
        db: *mut c_void,
        z_sql: *const c_char,
        n_byte: c_int,
        pp_stmt: *mut *mut c_void,
        pz_tail: *mut *const c_char,
    ) -> c_int;
    fn sqlite3_step(p_stmt: *mut c_void) -> c_int;
    fn sqlite3_column_count(p_stmt: *mut c_void) -> c_int;
    fn sqlite3_column_type(p_stmt: *mut c_void, i_col: c_int) -> c_int;
    fn sqlite3_column_int64(p_stmt: *mut c_void, i_col: c_int) -> i64;
    fn sqlite3_column_double(p_stmt: *mut c_void, i_col: c_int) -> f64;
    fn sqlite3_column_text(p_stmt: *mut c_void, i_col: c_int) -> *const c_uchar;
    fn sqlite3_finalize(p_stmt: *mut c_void) -> c_int;
    fn sqlite3_close_v2(db: *mut c_void) -> c_int;
}

#[derive(Clone, Debug)]
pub enum SqlCell {
    Null,
    Int(i64),
    Float(f64),
    Text(String),
}

impl SqlCell {
    pub fn as_str(&self) -> Option<&str> {
        if let SqlCell::Text(s) = self {
            Some(s.as_str())
        } else {
            None
        }
    }

    pub fn as_i64(&self) -> Option<i64> {
        match self {
            SqlCell::Int(v) => Some(*v),
            SqlCell::Float(f) if f.is_finite() => Some(*f as i64),
            SqlCell::Text(s) => s.trim().parse::<i64>().ok(),
            _ => None,
        }
    }
}

pub struct ReadonlySqlite {
    db: *mut c_void,
}

impl ReadonlySqlite {
    pub fn open_immutable(path: &Path) -> Option<Self> {
        if !path.is_file() {
            return None;
        }
        let path_str = path.to_str()?;
        let uri = format!("file:{}?mode=ro&immutable=1", encode_sqlite_uri_path(path_str));
        let c_uri = CString::new(uri).ok()?;
        let mut db: *mut c_void = ptr::null_mut();
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX;
        let rc = unsafe { sqlite3_open_v2(c_uri.as_ptr(), &mut db, flags, ptr::null()) };
        if rc != SQLITE_OK || db.is_null() {
            if !db.is_null() {
                unsafe {
                    sqlite3_close_v2(db);
                }
            }
            return None;
        }
        unsafe {
            sqlite3_busy_timeout(db, 800);
        }
        Some(Self { db })
    }

    pub fn query(&self, sql: &str) -> Option<Vec<Vec<SqlCell>>> {
        let c_sql = CString::new(sql).ok()?;
        let mut stmt: *mut c_void = ptr::null_mut();
        let rc = unsafe {
            sqlite3_prepare_v2(
                self.db,
                c_sql.as_ptr(),
                -1,
                &mut stmt,
                ptr::null_mut(),
            )
        };
        if rc != SQLITE_OK || stmt.is_null() {
            if !stmt.is_null() {
                unsafe {
                    sqlite3_finalize(stmt);
                }
            }
            return None;
        }

        let mut rows = Vec::new();
        let col_count = unsafe { sqlite3_column_count(stmt) }.max(0);
        loop {
            let step_rc = unsafe { sqlite3_step(stmt) };
            if step_rc == SQLITE_ROW {
                let mut row = Vec::with_capacity(col_count as usize);
                for col in 0..col_count {
                    let ctype = unsafe { sqlite3_column_type(stmt, col) };
                    let cell = match ctype {
                        SQLITE_NULL => SqlCell::Null,
                        SQLITE_INTEGER => SqlCell::Int(unsafe { sqlite3_column_int64(stmt, col) }),
                        SQLITE_FLOAT => SqlCell::Float(unsafe { sqlite3_column_double(stmt, col) }),
                        SQLITE_TEXT | _ => {
                            let ptr = unsafe { sqlite3_column_text(stmt, col) };
                            if ptr.is_null() {
                                SqlCell::Null
                            } else {
                                let cstr = unsafe { CStr::from_ptr(ptr as *const c_char) };
                                SqlCell::Text(cstr.to_string_lossy().into_owned())
                            }
                        }
                    };
                    row.push(cell);
                }
                rows.push(row);
            } else if step_rc == SQLITE_DONE {
                break;
            } else {
                unsafe {
                    sqlite3_finalize(stmt);
                }
                return None;
            }
        }

        unsafe {
            sqlite3_finalize(stmt);
        }
        Some(rows)
    }
}

impl Drop for ReadonlySqlite {
    fn drop(&mut self) {
        if !self.db.is_null() {
            unsafe {
                sqlite3_close_v2(self.db);
            }
            self.db = ptr::null_mut();
        }
    }
}

fn encode_sqlite_uri_path(path: &str) -> String {
    let mut out = String::with_capacity(path.len() + 16);
    for &b in path.as_bytes() {
        match b {
            b'/' | b'-' | b'_' | b'.' | b'~' | b'0'..=b'9' | b'A'..=b'Z' | b'a'..=b'z' => {
                out.push(b as char);
            }
            _ => {
                out.push_str(&format!("%{:02X}", b));
            }
        }
    }
    out
}
