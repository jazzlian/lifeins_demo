//! 정적 파일의 내용으로 버전 문자열을 만든다. 주소 뒤에 붙여 브라우저 캐시를 갱신한다.

use std::hash::{DefaultHasher, Hash, Hasher};
use std::{fs, path::Path};

fn main() {
    let dir = Path::new("static");
    println!("cargo:rerun-if-changed=static");
    let mut files: Vec<_> = fs::read_dir(dir).expect("static 폴더").filter_map(|e| Some(e.ok()?.path())).filter(|p| p.is_file()).collect();
    files.sort();
    let mut hash = DefaultHasher::new();
    for file in files {
        println!("cargo:rerun-if-changed={}", file.display());
        fs::read(&file).expect("정적 파일 읽기").hash(&mut hash);
    }
    println!("cargo:rustc-env=LIFEINS_ASSET_HASH={:x}", hash.finish());
}
