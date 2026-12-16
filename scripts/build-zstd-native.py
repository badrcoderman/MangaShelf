#!/usr/bin/env python3
"""Build pinned Zstd C and MSL JNI without invoking an upstream build script."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('msl_zstd_source', ROOT/'scripts/zstd-source.py')
source = importlib.util.module_from_spec(spec); spec.loader.exec_module(source)
EXPORTS = {
    'JNI_OnLoad_mslzstd', 'JNI_OnUnload_mslzstd',
    *('Java_com_squareup_zstd_'+suffix for suffix in [
        'JniZstdKt_createJniZstd', 'JniZstdKt_jniGetErrorName', 'JniZstdKt_createZstdCompressor',
        'JniZstdKt_createZstdDecompressor', 'JniZstdCompressor_setParameter',
        'JniZstdCompressor_compressStream2', 'JniZstdCompressor_close',
        'JniZstdDecompressor_decompressStream', 'JniZstdDecompressor_close'])}


def digest(path): return hashlib.sha256(path.read_bytes()).hexdigest()


def build(target='host'):
    lock, vendor = source.verify()
    out = ROOT/'build/zstd-native'/target; out.mkdir(parents=True, exist_ok=True)
    inputs = [Path(__file__), *source.inputs(), ROOT/'rust/mangashelf-zstd-jni/src/lib.rs', ROOT/'rust/mangashelf-zstd-jni/Cargo.toml', ROOT/'runtime-native/MSZstdJNI.h']
    if target == 'ios': inputs.append(ROOT/'scripts/verify_ios_archive.py')
    report = {'recorded_at': datetime.now(timezone.utc).isoformat(), 'passed': False,
              'scope': 'Pinned source-built native codec and authored JNI adapter. iOS target is compile/link inspection only, never device execution.',
              'target': target, 'ios_execution': False, 'sources': {str(p.relative_to(ROOT)): digest(p) for p in inputs}, 'commands': []}

    def run(command):
        result = subprocess.run(list(map(str, command)), cwd=ROOT, capture_output=True, text=True, timeout=180)
        entry = {'command': list(map(str, command)), 'exit_code': result.returncode, 'stdout': result.stdout, 'stderr': result.stderr}
        return result, entry

    def checked(command):
        result, entry = run(command); report['commands'].append(entry)
        if result.returncode: raise RuntimeError('Native build command failed: '+result.stderr[-4000:])
        return result

    try:
        if target not in ['host', 'ios'] or platform.system() not in ['Linux', 'Darwin']:
            raise RuntimeError('Supported native targets are Linux/macOS host or iOS device on macOS')
        if target == 'ios' and (platform.system() != 'Darwin' or not shutil.which('xcrun')):
            raise RuntimeError('iOS compilation requires macOS/Xcode; no host fallback')
        def pick_host_cc():
            candidates = []
            if os.environ.get('CC'): candidates.append(os.environ['CC'])
            for c in [shutil.which('cc'), '/usr/bin/clang', shutil.which('clang'), 'gcc']:
                if c and c not in candidates: candidates.append(c)
            for c in candidates:
                probe, _ = run([c, '--version'])
                if probe.returncode == 0: return [c]
            return ['cc']
        compiler = ['xcrun', '--sdk', 'iphoneos', 'clang'] if target == 'ios' else pick_host_cc()
        report['compiler'] = checked([*compiler, '--version']).stdout
        common = ['-std=c11', '-O2', '-fvisibility=hidden', '-DZSTD_DISABLE_ASM=1',
                  '-DZSTDLIB_VISIBLE=__attribute__((visibility("hidden")))']
        if target == 'ios':
            sdk = checked(['xcrun', '--sdk', 'iphoneos', '--show-sdk-path']).stdout.strip()
            report['sdk'] = sdk
            report['sdk_version'] = checked(['xcrun', '--sdk', 'iphoneos', '--show-sdk-version']).stdout.strip()
            if int(report['sdk_version'].split('.')[0]) < 26: raise RuntimeError('Xcode SDK 26 or later required')
            ios_target = os.environ.get('IOS_DEPLOYMENT_TARGET', '27.2')
            common += ['-target', f'arm64-apple-ios{ios_target}', '-isysroot', sdk]
        else: common += ['-fPIC']
        zstd = ROOT/lock['native']['source_root']
        jni = ROOT/lock['jni']['source_root']
        includes = ['-I'+str(zstd/'lib'), '-I'+str(jni/'src/java.base/share/native/include'), '-I'+str(jni/'src/java.base/unix/native/include')]
        c_sources = [p for p in vendor if p.is_relative_to(zstd) and p.suffix == '.c']
        if len(c_sources) != 26: raise RuntimeError('Unexpected Zstd C source set')
        objects = []
        commands = []
        for path in c_sources:
            output = out/(path.relative_to(zstd).as_posix().replace('/', '_')+'.o'); objects.append(output)
            commands.append([*compiler, *common, *includes, '-c', path, '-o', output])
        with ThreadPoolExecutor(max_workers=4) as pool: results = list(pool.map(run, commands))
        report['commands'].extend(entry for _, entry in results)
        failed = [entry for result, entry in results if result.returncode]
        if failed: raise RuntimeError('Zstd C compilation failed: '+failed[0]['stderr'][-4000:])

        cargo_bin = shutil.which('cargo') or str(Path.home()/'.cargo/bin/cargo')
        rustup_bin = shutil.which('rustup') or str(Path.home()/'.cargo/bin/rustup')
        if target == 'ios':
            rust_triple = 'aarch64-apple-ios'
        elif platform.system() == 'Darwin':
            rust_triple = 'aarch64-apple-darwin' if platform.machine() == 'arm64' else 'x86_64-apple-darwin'
        else:
            rust_triple = 'aarch64-unknown-linux-gnu' if platform.machine() == 'aarch64' else 'x86_64-unknown-linux-gnu'
        if Path(rustup_bin).is_file() or shutil.which('rustup'):
            installed_targets = subprocess.check_output([rustup_bin, 'target', 'list', '--installed'], text=True).splitlines()
            if rust_triple not in installed_targets:
                checked([rustup_bin, 'target', 'add', rust_triple])

        zstd_upstream = out/'libzstd_upstream.a'; zstd_upstream.unlink(missing_ok=True)
        if target == 'ios': checked(['xcrun', '--sdk', 'iphoneos', 'ar', 'rcs', zstd_upstream, *objects])
        else: checked(['ar', 'rcs', zstd_upstream, *objects])

        def build_rust_jni(features):
            cargo_env = os.environ.copy()
            cargo_env['CARGO_TARGET_DIR'] = str(ROOT/'build/rust-target')
            cargo_env['PATH'] = f"{Path(cargo_bin).parent}{os.pathsep}{cargo_env.get('PATH', '')}"
            if target == 'ios':
                cargo_env['RUSTFLAGS'] = (cargo_env.get('RUSTFLAGS', '') + ' -C target-feature=+crc').strip()
                cargo_env['IPHONEOS_DEPLOYMENT_TARGET'] = os.environ.get('IOS_DEPLOYMENT_TARGET', '27.2')
            cmd = [cargo_bin, 'build', '--manifest-path', str(ROOT/'rust/Cargo.toml'),
                   '-p', 'mangashelf-zstd-jni', '--target', rust_triple, '--release']
            if features:
                cmd += ['--no-default-features', '--features', ','.join(features)]
            res = subprocess.run(cmd, cwd=ROOT, env=cargo_env, capture_output=True, text=True, timeout=180)
            report['commands'].append({'command': cmd, 'exit_code': res.returncode, 'stdout': res.stdout, 'stderr': res.stderr})
            if res.returncode: raise RuntimeError('Rust Zstd JNI build failed: '+res.stderr[-4000:])
            src_a = ROOT/'build/rust-target'/rust_triple/'release/libmslzstd_jni.a'
            dst_a = out/('libmslzstd_jni-'+('-'.join(features) or 'dyn')+'.a')
            shutil.copyfile(src_a, dst_a)
            return dst_a

        def merge_archives(label, jni_archive):
            output = out/label; output.unlink(missing_ok=True)
            if target == 'ios':
                checked(['xcrun', '--sdk', 'iphoneos', 'libtool', '-static', '-o', output, zstd_upstream, jni_archive])
            elif platform.system() == 'Darwin':
                checked(['xcrun', 'libtool', '-static', '-o', output, zstd_upstream, jni_archive])
            else:
                out_rel = output.name
                zstd_rel = zstd_upstream.relative_to(out)
                jni_rel = jni_archive.relative_to(out)
                mri = f'CREATE {out_rel}\nADDLIB {zstd_rel}\nADDLIB {jni_rel}\nSAVE\nEND\n'
                res = subprocess.run(['ar', '-M'], input=mri, cwd=out, capture_output=True, text=True, timeout=60)
                report['commands'].append({'command': ['ar', '-M'], 'exit_code': res.returncode, 'stdout': res.stdout, 'stderr': res.stderr})
                if res.returncode: raise RuntimeError('ar merge failed: '+res.stderr)
            return output

        production = merge_archives('libmslzstd.a', build_rust_jni(['static-jni']))
        artifacts = [production, zstd_upstream]
        if target == 'host':
            test_static = merge_archives('libmslzstd-test.a', build_rust_jni(['static-jni', 'testing']))
            dynamic_jni = build_rust_jni(['testing'])
            shared = out/('libmslzstd.dylib' if platform.system() == 'Darwin' else 'libmslzstd.so')
            if platform.system() == 'Darwin':
                checked([*compiler, '-dynamiclib', *objects, '-Wl,-force_load,'+str(dynamic_jni), '-pthread', '-o', shared])
            else:
                checked([*compiler, '-shared', *objects, '-Wl,--whole-archive', dynamic_jni, '-Wl,--no-whole-archive', '-pthread', '-ldl', '-lm', '-o', shared])
            artifacts += [test_static, shared]
        else:
            platform_result = checked(['python3', ROOT/'scripts/verify_ios_archive.py', production])
            report['archive_platform'] = json.loads(platform_result.stdout)
            link_source = out/'link.c'
            link_source.write_text('#include "MSZstdJNI.h"\nint main(void) { return JNI_OnLoad_mslzstd(0, 0) != JNI_VERSION_1_8; }\n')
            executable = out/'MSLZstdLinkProbe'
            checked([*compiler, *common, *includes, '-I'+str(ROOT/'runtime-native'), link_source,
                     '-Xlinker', '-force_load', '-Xlinker', production, '-Wl,-export_dynamic', '-o', executable])
            symbols = checked(['xcrun', 'nm', '-gU', executable]).stdout
            names = {row.split()[-1].removeprefix('_') for row in symbols.splitlines() if row.split()}
            if not EXPORTS <= names or any(name.startswith('Java_mangashelf_host_ZstdNativeTestHooks') for name in names):
                raise RuntimeError('Missing production JNI exports or unexpected test hooks in iOS executable')
            report['verified_jni_exports'] = sorted(EXPORTS)
            report['test_hooks_absent'] = True
            report['link_load_commands'] = checked(['xcrun', 'otool', '-l', executable]).stdout
            artifacts += [executable]
        notices = out/'notices'; notices.mkdir(exist_ok=True)
        for component, names in [('native', ['LICENSE', 'COPYING']), ('jni', ['LICENSE', 'ADDITIONAL_LICENSE_INFO', 'ASSEMBLY_EXCEPTION'])]:
            for name in names:
                output = notices/(component+'-'+name+'.txt')
                shutil.copyfile(ROOT/lock[component]['source_root']/name, output); artifacts.append(output)
        for name, expected in report['sources'].items():
            if digest(ROOT/name) != expected: raise RuntimeError('Native build input changed: '+name)
        report['artifacts'] = [{'path': str(p.relative_to(ROOT)), 'bytes': p.stat().st_size, 'sha256': digest(p)} for p in artifacts]
        report['passed'] = True
    except Exception as error: report['failure'] = str(error)
    path = ROOT/('validation/zstd-native-'+target+'.json'); path.write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps({'passed': report['passed'], 'target': target, 'failure': report.get('failure'), 'report': str(path.relative_to(ROOT))}))
    if not report['passed']: raise RuntimeError(report.get('failure', 'Native codec build failed'))
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__); parser.add_argument('--target', choices=['host', 'ios'], default='host')
    build(parser.parse_args().target)
