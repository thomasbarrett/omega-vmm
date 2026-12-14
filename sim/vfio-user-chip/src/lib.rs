//! A simulated chip served over vfio-user: `backend` turns the client's
//! region accesses, DMA mappings and interrupt eventfds into the root
//! complex's, and `server::run` is the `vfio-user-<chip>` program.

pub mod backend;
pub mod server;
#[cfg(feature = "testing")]
pub mod testing;
