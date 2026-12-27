# ARM64 shared bitmap regression (0137)

Use a disposable live overlay and home volume. Let the first disk expansion
and restart finish. Run with HVF, 4 GiB RAM, virgl and `--live --seamless`.
Keep a copy of the serial log for each run. Shut down through RenkuOS.

1. Install R AppMarket 1.2.10-1 and RenkuHWP 0.51.0-1 from the test
   packages. Make sure only that version of RenkuHWP is active.
2. Open R AppMarket and RenkuHWP together. Type into a blank document.
   Switch focus back to the market as the icons load. Filter on
   `renkuhwp` and use the row's Update button (tested with 0.52.0-2).
3. Wait for completion. Check the old version is deactivated and the new
   one activated in the serial log. Revert in the market and repeat twice.
   Check both windows still respond, then relaunch the updated editor.

The original 2026.12.19.3 kernel panicked during bitmap teardown even
before the first transaction. Timing depends on a shared cache view in
a team whose translation map is still empty. The distinguishing stack is
`ClientMemoryAllocator::Free` → `_user_memory_advice` → `UnmapPages` →
`ProcessRange` with the assertion `ptPa != 0`. A plain pkgman install
does not exercise the same bitmap lifetime. Check for that assertion,
other PANIC lines and the kernel debugger prompt after each run.
