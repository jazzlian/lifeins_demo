//! 데이터모델 산출물을 저장소에 기록한다.

use std::path::Path;
use std::process::Command;

use anyhow::{Context, Result, bail};
use lifeins_model::{Model, ddl, dictionary, erd};

fn write(root: &Path, rel: &str, content: &str) -> Result<()> {
    let path = root.join(rel);
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    std::fs::write(&path, content).with_context(|| format!("{} 를 쓸 수 없습니다", path.display()))?;
    println!("저장: {rel}");
    Ok(())
}

/// 저장소가 아닌 곳에 파일을 흩뿌리지 않도록 확인한다
fn check_root(root: &Path) -> Result<()> {
    if !root.join("sql/04_generate_data.sql").exists() {
        bail!("{} 는 lifeins_demo 저장소가 아닙니다. 저장소 폴더에서 실행하거나 --root 로 지정하세요.", root.display());
    }
    Ok(())
}

pub fn ddl(root: &Path) -> Result<()> {
    check_root(root)?;
    let m = Model::load();
    write(root, "sql/01_schema.sql", &ddl::schema_sql(&m))?;
    write(root, "sql/02_partitions.sql", &ddl::partitions_sql(&m))?;
    write(root, "sql/05_constraints_indexes.sql", &ddl::constraints_sql(&m))?;
    write(root, "sql/99_drop_all.sql", &ddl::drop_sql())?;
    write(root, "docs/data_dictionary.md", &dictionary::markdown(&m))
}

pub fn erd(root: &Path, formats: &str) -> Result<()> {
    check_root(root)?;
    let formats: Vec<_> = formats.split(',').map(str::trim).filter(|f| !f.is_empty() && *f != "none").collect();
    for f in &formats {
        if !["svg", "png", "pdf"].contains(f) {
            bail!("지원하지 않는 ERD 형식입니다: {f}");
        }
    }
    if !formats.is_empty() && Command::new("dot").arg("-V").output().is_err() {
        bail!("Graphviz(dot)를 찾을 수 없습니다. https://graphviz.org 에서 설치하거나 --formats none 으로 dot 소스만 만드세요.");
    }
    for (base, source) in erd::diagrams(&Model::load()) {
        write(root, &format!("erd/{base}.dot"), &source)?;
        for f in &formats {
            render(&root.join("erd"), &base, f)?;
        }
    }
    write(root, "erd/README.md", erd::readme())
}

fn render(dir: &Path, base: &str, format: &str) -> Result<()> {
    let run = |dpi: Option<u32>| -> Result<std::process::Output> {
        let mut cmd = Command::new("dot");
        cmd.arg(format!("-T{format}"));
        if let Some(dpi) = dpi {
            cmd.arg(format!("-Gdpi={dpi}"));
        }
        cmd.arg("-o").arg(dir.join(format!("{base}.{format}"))).arg(dir.join(format!("{base}.dot")));
        cmd.output().context("dot 실행 실패")
    };
    let out = run((format == "png").then_some(110))?;
    let stderr = String::from_utf8_lossy(&out.stderr);
    if !out.status.success() {
        bail!("{base}.{format} 렌더링 실패: {}", stderr.chars().take(300).collect::<String>());
    }
    if format == "png" && stderr.contains("too large") {
        run(Some(60))?; // 그림이 너무 크면 해상도를 낮춰 다시 그린다
    }
    println!("저장: erd/{base}.{format}");
    Ok(())
}
