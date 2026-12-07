//! Zero-dependency Apple Property List (`bplist00` binary & XML v1.0) reader.
//!
//! Safely decodes nested dictionaries, arrays, strings, integers, booleans, and raw/base64
//! `<data>` payloads with strict bounds & recursion-depth guards (zero external crates).

#[derive(Clone, Debug, PartialEq)]
pub enum PlistValue {
    Bool(bool),
    Int(i64),
    Float(f64),
    Str(String),
    Data(Vec<u8>),
    Array(Vec<PlistValue>),
    Dict(Vec<(String, PlistValue)>),
}

const MAX_PLIST_DEPTH: usize = 32;

impl PlistValue {
    pub fn parse_bytes(bytes: &[u8]) -> Result<PlistValue, String> {
        if bytes.starts_with(b"bplist00") {
            parse_bplist(bytes)
        } else {
            let text = std::str::from_utf8(bytes)
                .map_err(|_| "invalid UTF-8 in XML plist".to_string())?;
            parse_xml_plist(text)
        }
    }

    pub fn as_dict(&self) -> Option<&[(String, PlistValue)]> {
        if let PlistValue::Dict(entries) = self {
            Some(entries.as_slice())
        } else {
            None
        }
    }

    pub fn as_array(&self) -> Option<&[PlistValue]> {
        if let PlistValue::Array(items) = self {
            Some(items.as_slice())
        } else {
            None
        }
    }

    pub fn as_str(&self) -> Option<&str> {
        if let PlistValue::Str(s) = self {
            Some(s.as_str())
        } else {
            None
        }
    }

    pub fn as_bool(&self) -> Option<bool> {
        if let PlistValue::Bool(b) = self {
            Some(*b)
        } else {
            None
        }
    }

    pub fn as_i64(&self) -> Option<i64> {
        if let PlistValue::Int(n) = self {
            Some(*n)
        } else {
            None
        }
    }

    pub fn as_data(&self) -> Option<&[u8]> {
        if let PlistValue::Data(b) = self {
            Some(b.as_slice())
        } else {
            None
        }
    }

    pub fn get(&self, key: &str) -> Option<&PlistValue> {
        if let PlistValue::Dict(entries) = self {
            for (k, v) in entries {
                if k == key {
                    return Some(v);
                }
            }
        }
        None
    }

    pub fn get_str(&self, key: &str) -> Option<&str> {
        self.get(key).and_then(PlistValue::as_str)
    }

    pub fn get_bool(&self, key: &str) -> Option<bool> {
        self.get(key).and_then(PlistValue::as_bool)
    }

    pub fn get_i64(&self, key: &str) -> Option<i64> {
        self.get(key).and_then(PlistValue::as_i64)
    }
}

// ================================ bplist00 ================================

fn read_be_uint(slice: &[u8]) -> Option<u64> {
    if slice.is_empty() || slice.len() > 8 {
        return None;
    }
    let mut val = 0u64;
    for &b in slice {
        val = (val << 8) | (b as u64);
    }
    Some(val)
}

fn read_bplist_len(data: &[u8], marker_pos: usize, low_nibble: u8) -> Option<(usize, usize)> {
    if low_nibble < 0x0F {
        return Some((low_nibble as usize, marker_pos + 1));
    }
    let int_marker = *data.get(marker_pos + 1)?;
    if (int_marker & 0xF0) != 0x10 {
        return None;
    }
    let int_bytes = 1usize.checked_shl((int_marker & 0x0F) as u32)?;
    let start = marker_pos + 2;
    let end = start.checked_add(int_bytes)?;
    let n = read_be_uint(data.get(start..end)?)? as usize;
    Some((n, end))
}

struct BplistCtx<'a> {
    data: &'a [u8],
    offsets: Vec<usize>,
    ref_size: usize,
    payload_end: usize,
}

impl<'a> BplistCtx<'a> {
    fn decode_obj(&self, obj_idx: usize, depth: usize) -> Result<PlistValue, String> {
        if depth > MAX_PLIST_DEPTH {
            return Err("bplist recursion limit exceeded".to_string());
        }
        let off = *self
            .offsets
            .get(obj_idx)
            .ok_or_else(|| "bplist object ref out of range".to_string())?;
        if off >= self.payload_end {
            return Err("bplist object offset out of bounds".to_string());
        }
        let marker = *self
            .data
            .get(off)
            .ok_or_else(|| "bplist unexpected EOF".to_string())?;

        match marker {
            0x08 => Ok(PlistValue::Bool(false)),
            0x09 => Ok(PlistValue::Bool(true)),
            0x10..=0x13 => {
                let nbytes = 1usize << (marker & 0x0F);
                let slice = self
                    .data
                    .get(off + 1..off + 1 + nbytes)
                    .ok_or_else(|| "bplist int truncated".to_string())?;
                let val = if nbytes == 8 {
                    i64::from_be_bytes([
                        slice[0], slice[1], slice[2], slice[3], slice[4], slice[5], slice[6],
                        slice[7],
                    ])
                } else {
                    read_be_uint(slice).unwrap_or(0) as i64
                };
                Ok(PlistValue::Int(val))
            }
            0x22 => {
                let slice = self
                    .data
                    .get(off + 1..off + 5)
                    .ok_or_else(|| "bplist f32 truncated".to_string())?;
                let v = f32::from_be_bytes([slice[0], slice[1], slice[2], slice[3]]) as f64;
                Ok(PlistValue::Float(v))
            }
            0x23 => {
                let slice = self
                    .data
                    .get(off + 1..off + 9)
                    .ok_or_else(|| "bplist f64 truncated".to_string())?;
                let v = f64::from_be_bytes([
                    slice[0], slice[1], slice[2], slice[3], slice[4], slice[5], slice[6], slice[7],
                ]);
                Ok(PlistValue::Float(v))
            }
            0x33 => {
                // NSDate (8-byte float seconds since 2001-01-01) -> Float
                let slice = self
                    .data
                    .get(off + 1..off + 9)
                    .ok_or_else(|| "bplist date truncated".to_string())?;
                let v = f64::from_be_bytes([
                    slice[0], slice[1], slice[2], slice[3], slice[4], slice[5], slice[6], slice[7],
                ]);
                Ok(PlistValue::Float(v))
            }
            0x40..=0x4F => {
                let (len, start) = read_bplist_len(self.data, off, marker & 0x0F)
                    .ok_or_else(|| "bplist data length invalid".to_string())?;
                let end = start
                    .checked_add(len)
                    .filter(|&e| e <= self.payload_end)
                    .ok_or_else(|| "bplist data out of bounds".to_string())?;
                Ok(PlistValue::Data(self.data[start..end].to_vec()))
            }
            0x50..=0x5F => {
                let (len, start) = read_bplist_len(self.data, off, marker & 0x0F)
                    .ok_or_else(|| "bplist ascii length invalid".to_string())?;
                let end = start
                    .checked_add(len)
                    .filter(|&e| e <= self.payload_end)
                    .ok_or_else(|| "bplist ascii out of bounds".to_string())?;
                Ok(PlistValue::Str(
                    String::from_utf8_lossy(&self.data[start..end]).into_owned(),
                ))
            }
            0x60..=0x6F => {
                let (char_len, start) = read_bplist_len(self.data, off, marker & 0x0F)
                    .ok_or_else(|| "bplist utf16 length invalid".to_string())?;
                let byte_len = char_len
                    .checked_mul(2)
                    .ok_or_else(|| "bplist utf16 overflow".to_string())?;
                let end = start
                    .checked_add(byte_len)
                    .filter(|&e| e <= self.payload_end)
                    .ok_or_else(|| "bplist utf16 out of bounds".to_string())?;
                let units: Vec<u16> = self.data[start..end]
                    .chunks_exact(2)
                    .map(|c| u16::from_be_bytes([c[0], c[1]]))
                    .collect();
                Ok(PlistValue::Str(String::from_utf16_lossy(&units)))
            }
            0xA0..=0xAF => {
                let (count, refs_start) = read_bplist_len(self.data, off, marker & 0x0F)
                    .ok_or_else(|| "bplist array length invalid".to_string())?;
                let total_bytes = count
                    .checked_mul(self.ref_size)
                    .ok_or_else(|| "bplist array overflow".to_string())?;
                let refs_end = refs_start
                    .checked_add(total_bytes)
                    .filter(|&e| e <= self.payload_end)
                    .ok_or_else(|| "bplist array refs out of bounds".to_string())?;
                let mut items = Vec::with_capacity(count.min(4096));
                for i in 0..count {
                    let s = refs_start + i * self.ref_size;
                    let r = read_be_uint(&self.data[s..s + self.ref_size])
                        .ok_or_else(|| "bplist bad item ref".to_string())?
                        as usize;
                    if s + self.ref_size > refs_end {
                        return Err("bplist ref bounds".to_string());
                    }
                    items.push(self.decode_obj(r, depth + 1)?);
                }
                Ok(PlistValue::Array(items))
            }
            0xD0..=0xDF => {
                let (count, refs_start) = read_bplist_len(self.data, off, marker & 0x0F)
                    .ok_or_else(|| "bplist dict length invalid".to_string())?;
                let keys_bytes = count
                    .checked_mul(self.ref_size)
                    .ok_or_else(|| "bplist dict overflow".to_string())?;
                let vals_start = refs_start
                    .checked_add(keys_bytes)
                    .ok_or_else(|| "bplist dict vals overflow".to_string())?;
                let vals_end = vals_start
                    .checked_add(keys_bytes)
                    .filter(|&e| e <= self.payload_end)
                    .ok_or_else(|| "bplist dict refs out of bounds".to_string())?;
                let _ = vals_end;
                let mut entries = Vec::with_capacity(count.min(4096));
                for i in 0..count {
                    let ks = refs_start + i * self.ref_size;
                    let vs = vals_start + i * self.ref_size;
                    let k_ref = read_be_uint(&self.data[ks..ks + self.ref_size])
                        .ok_or_else(|| "bplist bad key ref".to_string())?
                        as usize;
                    let v_ref = read_be_uint(&self.data[vs..vs + self.ref_size])
                        .ok_or_else(|| "bplist bad val ref".to_string())?
                        as usize;
                    let k_val = self.decode_obj(k_ref, depth + 1)?;
                    let Some(k_str) = k_val.as_str().map(String::from) else {
                        continue;
                    };
                    let v_val = self.decode_obj(v_ref, depth + 1)?;
                    entries.push((k_str, v_val));
                }
                Ok(PlistValue::Dict(entries))
            }
            _ => Ok(PlistValue::Str(String::new())),
        }
    }
}

fn parse_bplist(data: &[u8]) -> Result<PlistValue, String> {
    if data.len() < 40 || !data.starts_with(b"bplist00") {
        return Err("invalid bplist00 header".to_string());
    }
    let payload_end = data.len() - 32;
    let trailer = &data[payload_end..];
    let offset_size = trailer[6] as usize;
    let ref_size = trailer[7] as usize;
    if !matches!(offset_size, 1 | 2 | 4 | 8) || !matches!(ref_size, 1 | 2 | 4 | 8) {
        return Err("invalid bplist trailer sizes".to_string());
    }
    let num_objects = read_be_uint(&trailer[8..16]).unwrap_or(0) as usize;
    let top_object = read_be_uint(&trailer[16..24]).unwrap_or(0) as usize;
    let offset_table_start = read_be_uint(&trailer[24..32]).unwrap_or(0) as usize;

    if num_objects == 0 || num_objects > 65_536 || top_object >= num_objects {
        return Err("invalid bplist object counts".to_string());
    }
    let table_bytes = num_objects
        .checked_mul(offset_size)
        .ok_or_else(|| "bplist offset table overflow".to_string())?;
    let table_end = offset_table_start
        .checked_add(table_bytes)
        .ok_or_else(|| "bplist offset table bounds overflow".to_string())?;
    if table_end > payload_end {
        return Err("bplist offset table exceeds file".to_string());
    }

    let mut offsets = Vec::with_capacity(num_objects);
    for i in 0..num_objects {
        let s = offset_table_start + i * offset_size;
        let off = read_be_uint(&data[s..s + offset_size])
            .ok_or_else(|| "bplist bad offset entry".to_string())? as usize;
        offsets.push(off);
    }

    let ctx = BplistCtx {
        data,
        offsets,
        ref_size,
        payload_end,
    };
    ctx.decode_obj(top_object, 0)
}

// =============================== XML Plist ================================

struct XmlScanner<'a> {
    src: &'a str,
    pos: usize,
}

impl<'a> XmlScanner<'a> {
    fn skip_trivia(&mut self) {
        loop {
            let rest = &self.src[self.pos..];
            let trimmed = rest.trim_start();
            self.pos += rest.len() - trimmed.len();
            let rest = &self.src[self.pos..];
            if rest.starts_with("<?") {
                if let Some(end) = rest.find("?>") {
                    self.pos += end + 2;
                    continue;
                }
            } else if rest.starts_with("<!--") {
                if let Some(end) = rest.find("-->") {
                    self.pos += end + 3;
                    continue;
                }
            } else if rest.starts_with("<!DOCTYPE") || rest.starts_with("<!doctype") {
                if let Some(end) = rest.find('>') {
                    self.pos += end + 1;
                    continue;
                }
            }
            break;
        }
    }

    fn next_tag(&mut self) -> Result<String, String> {
        self.skip_trivia();
        let rest = &self.src[self.pos..];
        if !rest.starts_with('<') {
            return Err("expected XML '<' tag".to_string());
        }
        let end = rest
            .find('>')
            .ok_or_else(|| "unclosed XML tag".to_string())?;
        let tag_inner = rest[1..end].trim().to_string();
        self.pos += end + 1;
        Ok(tag_inner)
    }

    fn read_until_close(&mut self, close_tag: &str) -> Result<String, String> {
        let rest = &self.src[self.pos..];
        let end = rest
            .find(close_tag)
            .ok_or_else(|| format!("missing closing tag {}", close_tag))?;
        let inner = &rest[..end];
        self.pos += end + close_tag.len();
        Ok(unescape_xml(inner))
    }

    fn parse_element(&mut self, tag: &str, depth: usize) -> Result<PlistValue, String> {
        if depth > MAX_PLIST_DEPTH {
            return Err("XML plist depth exceeded".to_string());
        }
        let clean = tag.trim();
        if clean == "true/" || clean == "true /" {
            return Ok(PlistValue::Bool(true));
        }
        if clean == "false/" || clean == "false /" {
            return Ok(PlistValue::Bool(false));
        }
        if clean == "string/" || clean == "string /" {
            return Ok(PlistValue::Str(String::new()));
        }
        if clean == "data/" || clean == "data /" {
            return Ok(PlistValue::Data(Vec::new()));
        }
        if clean == "array/" || clean == "array /" {
            return Ok(PlistValue::Array(Vec::new()));
        }
        if clean == "dict/" || clean == "dict /" {
            return Ok(PlistValue::Dict(Vec::new()));
        }

        let tag_name = clean.split_whitespace().next().unwrap_or(clean);
        match tag_name {
            "string" | "date" => Ok(PlistValue::Str(self.read_until_close(&format!(
                "</{}>",
                tag_name
            ))?)),
            "integer" => {
                let s = self.read_until_close("</integer>")?;
                let n = s
                    .trim()
                    .parse::<i64>()
                    .map_err(|_| "invalid XML plist integer".to_string())?;
                Ok(PlistValue::Int(n))
            }
            "real" => {
                let s = self.read_until_close("</real>")?;
                let f = s
                    .trim()
                    .parse::<f64>()
                    .map_err(|_| "invalid XML plist real".to_string())?;
                Ok(PlistValue::Float(f))
            }
            "data" => {
                let b64 = self.read_until_close("</data>")?;
                let bytes = decode_base64(&b64)?;
                Ok(PlistValue::Data(bytes))
            }
            "array" => {
                let mut items = Vec::new();
                loop {
                    let t = self.next_tag()?;
                    if t == "/array" {
                        break;
                    }
                    items.push(self.parse_element(&t, depth + 1)?);
                }
                Ok(PlistValue::Array(items))
            }
            "dict" => {
                let mut entries = Vec::new();
                loop {
                    let kt = self.next_tag()?;
                    if kt == "/dict" {
                        break;
                    }
                    let key_str = if kt == "key/" || kt == "key /" {
                        String::new()
                    } else if kt == "key" {
                        self.read_until_close("</key>")?
                    } else {
                        return Err(format!("expected <key> in <dict>, got <{}>", kt));
                    };
                    let vt = self.next_tag()?;
                    if vt == "/dict" {
                        return Err("missing value before </dict>".to_string());
                    }
                    let val = self.parse_element(&vt, depth + 1)?;
                    entries.push((key_str, val));
                }
                Ok(PlistValue::Dict(entries))
            }
            _ => Err(format!("unsupported XML plist element <{}>", tag_name)),
        }
    }
}

fn unescape_xml(s: &str) -> String {
    if !s.contains('&') {
        return s.to_string();
    }
    s.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}

fn decode_base64(input: &str) -> Result<Vec<u8>, String> {
    let mut clean: Vec<u8> = Vec::with_capacity(input.len());
    for b in input.bytes() {
        if !b.is_ascii_whitespace() {
            clean.push(b);
        }
    }
    if clean.is_empty() {
        return Ok(Vec::new());
    }
    if clean.len() % 4 != 0 {
        return Err("invalid base64 length".to_string());
    }
    let val_of = |b: u8| -> Option<u8> {
        match b {
            b'A'..=b'Z' => Some(b - b'A'),
            b'a'..=b'z' => Some(b - b'a' + 26),
            b'0'..=b'9' => Some(b - b'0' + 52),
            b'+' => Some(62),
            b'/' => Some(63),
            _ => None,
        }
    };
    let mut out = Vec::with_capacity((clean.len() / 4) * 3);
    for chunk in clean.chunks_exact(4) {
        let a = val_of(chunk[0]).ok_or_else(|| "invalid base64 char".to_string())?;
        let b = val_of(chunk[1]).ok_or_else(|| "invalid base64 char".to_string())?;
        out.push((a << 2) | (b >> 4));
        if chunk[2] != b'=' {
            let c = val_of(chunk[2]).ok_or_else(|| "invalid base64 char".to_string())?;
            out.push((b << 4) | (c >> 2));
            if chunk[3] != b'=' {
                let d = val_of(chunk[3]).ok_or_else(|| "invalid base64 char".to_string())?;
                out.push((c << 6) | d);
            }
        }
    }
    Ok(out)
}

fn parse_xml_plist(text: &str) -> Result<PlistValue, String> {
    let mut sc = XmlScanner { src: text, pos: 0 };
    let first = sc.next_tag()?;
    if !first.starts_with("plist") {
        return Err("missing root <plist> tag".to_string());
    }
    let root_tag = sc.next_tag()?;
    let val = sc.parse_element(&root_tag, 0)?;
    Ok(val)
}
