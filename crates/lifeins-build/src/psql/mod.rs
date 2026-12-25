//! psql 스크립트를 psql 없이 실행한다.

mod run;
pub mod script;
pub mod table;

pub use run::{Runner, Sink};
