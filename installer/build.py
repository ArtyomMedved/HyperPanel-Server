"""Build and check the self-contained Windows x64 setup without installing it."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess as sp
import tempfile
import zipfile

BASE = Path(__file__).resolve().parents[1]
OUT = BASE / 'dist'
EXE = OUT / 'HyperPanel-Server-0.3.0-beta.3.1-Setup.exe'
WINDOWS = os.name == 'nt'


def compiler():
    if WINDOWS:
        finder = Path(os.environ['ProgramFiles(x86)']) / 'Microsoft Visual Studio/Installer/vswhere.exe'
        vs = sp.check_output([finder, '-latest', '-products', '*', '-requires',
                              'Microsoft.Component.MSBuild', '-property', 'installationPath',
                              '-utf8'], encoding='utf-8').strip()
        tool = Path(vs) / 'MSBuild/Current/Bin/Roslyn/csc.exe'
        refs = Path(os.environ['WINDIR']) / 'Microsoft.NET/Framework64/v4.0.30319'
    else:
        tool = Path(shutil.which('csc') or 'csc').resolve()
        refs = tool.parents[1] / 'lib/mono/4.7.1-api'
    if not tool.is_file() or not (refs / 'mscorlib.dll').is_file():
        raise SystemExit('Install Roslyn csc and the .NET Framework reference assemblies.')
    libraries = ['mscorlib', 'System', 'System.Core', 'System.Drawing', 'System.Windows.Forms',
                 'System.IO.Compression', 'System.IO.Compression.FileSystem']
    return [tool, '-nologo', '-noconfig', '-nostdlib+', '-deterministic+', '-codepage:65001',
            '-platform:x64', '-optimize+', '-pathmap:'+str(BASE)+'=/_/src',
            *['-r:'+str(refs / (name+'.dll')) for name in libraries]]


def uninstaller(folder, csc, run):
    exe = folder / 'uninstall.exe'
    sp.run([*csc, '-target:winexe', '-win32icon:installer/setup.ico',
            '-resource:installer/Uninstall.ps1,Uninstall.ps1', '-out:'+str(exe),
            'installer/Uninstall.cs'], check=True)
    sp.run([*run, str(exe), '--check'], check=True)
    return exe


def payload(folder, uninstall_exe):
    rtc = folder / 'hp-rtc.exe'
    sp.run(['go', 'build', '-trimpath', '-buildvcs=false', '-o', rtc, '.'], cwd='rtc',
           env=dict(os.environ, GOOS='windows', GOARCH='amd64', CGO_ENABLED='0'), check=True)
    package = folder / 'server.zip'
    # Never inherit checkout mtimes, host permissions or OS-specific path separators.
    with zipfile.ZipFile(package, 'w') as archive:
        def add(source, name):
            entry = zipfile.ZipInfo(name)
            entry.create_system = 0
            archive.writestr(entry, Path(source).read_bytes(), compress_type=zipfile.ZIP_DEFLATED)
        paths = sp.check_output(['git', 'ls-files', '-z']).decode('utf-8').split('\0')
        assets = ('.mjs', '.js', '.css', '.png', '.html', '.webmanifest', 'Install.ps1', 'THIRD-PARTY.txt')
        for path in sorted(paths):
            if '.test.' not in path and (path.startswith(('scripts/', 'mac-client/')) or
                                       ('/' not in path and path.endswith(assets))):
                add(path, path)
        add('installer/Configure.ps1', 'Configure.ps1')
        for script in ('Desktop.ps1', 'Uninstall.ps1', 'Update.ps1'):
            add('installer/'+script, script)
        add(uninstall_exe, 'uninstall.exe')
        add(rtc, 'rtc/hp-rtc.exe')
    return package


def main():
    os.chdir(BASE)
    OUT.mkdir(exist_ok=True)
    csc = compiler()
    run = [] if WINDOWS else ['mono']
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        for test, source in [('PlanTests', 'InstallPlan'), ('DownloadTests', 'PackageDownload')]:
            exe = folder / (test+'.exe')
            sp.run([*csc, '-out:'+str(exe), 'installer/'+source+'.cs', 'installer/'+test+'.cs'], check=True)
            sp.run([*run, exe], check=True)
        built_uninstaller = uninstaller(folder, csc, run)
        package = payload(folder, built_uninstaller)
        with zipfile.ZipFile(package) as archive:
            names = archive.namelist()
            if archive.testzip() or len(set(names)) != len(names):
                raise ValueError('Invalid payload')
            for name in ('Install.ps1', 'Update.ps1', 'Desktop.ps1', 'Configure.ps1',
                         'Uninstall.ps1', 'uninstall.exe',
                         'server.mjs', 'scripts/vm-settings.ps1', 'rtc/hp-rtc.exe'):
                if not archive.getinfo(name).file_size:
                    raise ValueError(name)
        sp.run([*csc, '-target:winexe', '-win32icon:installer/setup.ico',
                '-resource:'+str(package)+',server.zip', '-out:'+str(EXE),
                'installer/Setup.cs', 'installer/InstallPlan.cs', 'installer/PackageDownload.cs'], check=True)
        sp.run([*run, EXE, '--check'], check=True)
        portable = OUT / 'HyperPanel-Server-0.3.0-beta.3.1-Windows-x64.zip'
        shutil.copyfile(package, portable)
    for artifact in (EXE, portable):
        digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
        Path(str(artifact)+'.sha256').write_bytes((digest+'  '+artifact.name+'\n').encode('ascii'))
        print(digest, artifact)


if __name__ == '__main__':
    main()
