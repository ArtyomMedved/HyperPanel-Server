"""Build on macOS with Python 3, Go and Mono."""
from pathlib import Path
import subprocess as sp, zipfile, hashlib, os, tempfile
base=Path(__file__).resolve().parents[1]
os.chdir(base)
out=base/'dist'
out.mkdir(exist_ok=True)
exe=out/'HyperPanel-Server-0.3.0-beta.2-Setup.exe'
with tempfile.TemporaryDirectory() as tmp:
    checks=Path(tmp)/'PlanTests.exe'
    sp.run(['mcs','-sdk:4.6.2','-out:'+str(checks),'installer/InstallPlan.cs','installer/PlanTests.cs'],check=True)
    sp.run(['mono',checks],check=True)
    downloads=Path(tmp)/'DownloadTests.exe'
    sp.run(['mcs','-sdk:4.7.1','-out:'+str(downloads),'installer/PackageDownload.cs','installer/DownloadTests.cs'],check=True)
    sp.run(['mono',downloads],check=True)
    rtc=Path(tmp)/'hp-rtc.exe'
    sp.run(['go','build','-trimpath','-buildvcs=false','-o',rtc,'.'],cwd='rtc',
           env=dict(os.environ,GOOS='windows',GOARCH='amd64',CGO_ENABLED='0'),check=True)
    package=Path(tmp)/'server.zip'
    with zipfile.ZipFile(package,'w',zipfile.ZIP_DEFLATED) as z:
        for f in sp.check_output(['git','ls-files'],text=True).splitlines():
            if '.test.' not in f and (f.startswith(('scripts/','mac-client/')) or
                ('/' not in f and f.endswith(('.mjs','.js','.css','.png','.html','.webmanifest','Install.ps1','THIRD-PARTY.txt')))):
                z.write(f)
        z.write('installer/Configure.ps1','Configure.ps1')
        z.write(rtc,'rtc/hp-rtc.exe')
    sp.run(['mcs','-sdk:4.7.1','-platform:x64','-target:winexe','-optimize+',
        '-r:System.Drawing','-r:System.Windows.Forms','-r:System.IO.Compression',
        '-r:System.IO.Compression.FileSystem','-win32icon:installer/setup.ico',
        '-resource:'+str(package)+',server.zip','-out:'+str(exe),'installer/Setup.cs','installer/InstallPlan.cs','installer/PackageDownload.cs'],check=True)
    sp.run(['mono',exe,'--check'],check=True)
digest=hashlib.sha256(exe.read_bytes()).hexdigest()
Path(str(exe)+'.sha256').write_text(digest+'  '+exe.name+'\n')
print(digest,exe)
