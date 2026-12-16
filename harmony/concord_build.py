"""Build the pinned Concord mobile ABI with the HarmonyOS Native SDK."""
import os
import subprocess
from pathlib import Path

TARGET = 'aarch64-unknown-linux-ohos'


def dns_handoff(source):
    # The UI and VPN engines run in different processes and cannot share dns.listen.
    start = '        self.set_running(true);\n        if let Some(applied) = state.as_ref() {'
    stop = '        self.set_running(false);\n        self.listeners.stop_all(&self.own).await;'
    if source.count(start) != 1 or source.count(stop) != 1:
        raise ValueError('Review Concord DNS listener handoff')
    return source.replace(start, start + """
            if let Some(runtime) = self.runtime() {
                self.sync_dns_server(applied, &runtime).await;
            }""").replace(stop, stop + """
        if std::env::var_os("HM_VPN_CORE").is_none() {
            if let Some(stopped) = self.dns_server.lock().await.take() {
                stopped.stop().await;
            }
            self.faults.set_dns(None);
        }""")


def rust_env(native):
    llvm = native / 'llvm/bin'
    clang = llvm / 'clang.exe'
    inc = Path(subprocess.check_output([clang, '-print-resource-dir'], text=True).strip()) / 'include'
    flags = ['--target=aarch64-linux-ohos', '--sysroot=' + (native / 'sysroot').as_posix()]
    rust_flags = ['-Clink-arg=' + arg for arg in flags]
    c_flags = [*flags, '-D__MUSL__']
    for directory, alias in [(Path.home(), '/home/builder'), (Path(__file__).resolve().parents[1], '/project')]:
        for prefix in dict.fromkeys((str(directory), directory.as_posix())):
            rust_flags.append(f'--remap-path-prefix={prefix}={alias}')
            c_flags.append(f'-ffile-prefix-map={prefix}={alias}')
    env = dict(os.environ, LIBCLANG_PATH=str(llvm),
             CC_aarch64_unknown_linux_ohos=str(clang),
             CXX_aarch64_unknown_linux_ohos=str(llvm / 'clang++.exe'),
             AR_aarch64_unknown_linux_ohos=str(llvm / 'llvm-ar.exe'),
             RANLIB_aarch64_unknown_linux_ohos=str(llvm / 'llvm-ranlib.exe'),
             CFLAGS_aarch64_unknown_linux_ohos=subprocess.list2cmdline(c_flags),
             CXXFLAGS_aarch64_unknown_linux_ohos=subprocess.list2cmdline(c_flags),
             BINDGEN_EXTRA_CLANG_ARGS_aarch64_unknown_linux_ohos=subprocess.list2cmdline(
                 [*flags, '-D__MUSL__', '-isystem', inc.as_posix()]),
             CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER=str(clang),
             CARGO_ENCODED_RUSTFLAGS='\x1f'.join(rust_flags),
             CMAKE_GENERATOR_aarch64_unknown_linux_ohos='Ninja',
             CMAKE_TOOLCHAIN_FILE_aarch64_unknown_linux_ohos=(native/'build/cmake/ohos.toolchain.cmake').as_posix(),
             PATH=os.pathsep.join([str(native/'build-tools/cmake/bin'),str(llvm),os.environ['PATH']]),
             CARGO_PROFILE_RELEASE_LTO='off',CARGO_PROFILE_RELEASE_CODEGEN_UNITS='8')
    return env


def prepare_concord(root):
    source = root / 'concord'
    dest = root / '.build/concord'
    stamp = dest / '.upstream'
    revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=source)
    if stamp.exists() and stamp.read_bytes() != revision:
        dest = dest.with_name('concord-' + revision.decode().strip())
        stamp = dest / '.upstream'
    if not stamp.exists() or stamp.read_bytes() != revision:
        dest.mkdir(parents=True, exist_ok=True)
        if any(dest.iterdir()):
            raise RuntimeError('Expected an empty disposable Concord build directory')
        subprocess.run(['git', 'checkout-index', '--all', '--prefix=' + dest.as_posix() + '/'], cwd=source, check=True)
        stamp.write_bytes(revision)
    for path in (source / 'crates/tun/src').rglob('*.rs'):
        content = path.read_text('utf8')
        updated = content.replace('target_os = "android"', 'any(target_os = "android", target_env = "ohos")')
        updated = updated.replace('target_os = "linux"', 'all(target_os = "linux", not(target_env = "ohos"))')
        if updated != content:
            output = dest / path.relative_to(source)
            if output.read_text('utf8') != updated:
                output.write_text(updated, encoding='utf8', newline='\n')
    epoll = Path('vendor/mio/src/sys/unix/selector/epoll.rs')
    data = (source / epoll).read_text('utf8')
    guard = '#[cfg(target_os = "linux")]'
    if data.count(guard) != 2:
        raise ValueError('Review the Concord timer backend')
    data = data.replace(guard, '#[cfg(all(target_os = "linux", not(target_env = "ohos")))]')
    if (dest / epoll).read_text('utf8') != data:
        (dest / epoll).write_text(data, encoding='utf8', newline='\n')
    reconcile = Path('crates/engine/src/engine/reconcile.rs')
    data = dns_handoff((source / reconcile).read_text('utf8'))
    if (dest / reconcile).read_text('utf8') != data:
        (dest / reconcile).write_text(data, encoding='utf8', newline='\n')
    geo = Path('crates/rules/src/geo/mod.rs')
    data = (source / geo).read_text('utf8')
    missing = 'GeoError::Missing { .. } | GeoError::Load(_) | GeoError::DecodeSite { .. } => None,'
    if data.count(missing) != 1:
        raise ValueError('Review the Concord geo retry contract')
    data = data.replace(missing, 'GeoError::DecodeSite { source, .. } if matches!(&**source, DatError::CodeNotFound) => Some(GeoFile::GeoSite),\n            ' + missing)
    if (dest / geo).read_text('utf8') != data:
        (dest / geo).write_text(data, encoding='utf8', newline='\n')
    manifest = dest/'Cargo.toml'
    original = (source / 'Cargo.toml').read_text('utf8')
    if original.count('rquickjs = { version = "0.14",') != 1:
        raise ValueError('Review QuickJS bindings for the OHOS target')
    text = original.replace('rquickjs = { version = "0.14",', 'rquickjs = { features = ["bindgen"], version = "0.14",')
    if manifest.read_text('utf8') != text:
        manifest.write_text(text, encoding='utf8', newline='\n')
    return dest


def build_concord(root, env):
    dest = prepare_concord(root)
    shim = root / '.build/ohos-link'
    shim.mkdir(exist_ok=True)
    (shim / 'libstdc++.a').write_text('INPUT(-lc++_static -lc++abi -lunwind)', encoding='ascii')
    subprocess.run(['cargo', 'rustc', '--locked', '--release', '--target', TARGET, '-p',
                    'concord-android', '--lib', '--', '-L', 'native=' + shim.as_posix()],
                   cwd=dest, env=env, check=True)
