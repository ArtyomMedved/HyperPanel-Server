using System;
using System.IO;
using System.Net;
using System.Text;

static class DownloadTests {
    const string Name="Test MSI", Url="https://example.invalid/package.msi";
    const string Digest="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"; // SHA-256 of abc
    const string Detail="private-test-detail";

    static void Refuses(string folder,string stage,Action<string,string> download){
        string file=Path.Combine(folder,Guid.NewGuid().ToString("N")+".msi");
        try{PackageDownload.Fetch(Name,Url,Digest,file,download);}
        catch(InvalidOperationException ex){
            string text=ex.Message;
            if(!text.Contains(Name) || text.IndexOf(stage,StringComparison.OrdinalIgnoreCase)<0 ||
               text.Contains(Detail) || text.Contains(folder) || text.Contains(Url))
                throw new Exception("Missing context or private details in download error");
            return;
        }
        throw new Exception("Expected download or checksum failure");
    }

    static void Main(){
        string folder=Path.Combine(Path.GetTempPath(),Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        try{
            string file=Path.Combine(folder,"package.msi");
            PackageDownload.Fetch(Name,Url,Digest,file,(url,path)=>{
                if(url!=Url || path!=file)throw new Exception("Unexpected download destination");
                File.WriteAllBytes(path,Encoding.ASCII.GetBytes("abc"));
            });
            if(File.ReadAllText(file)!="abc")throw new Exception("Verified file missing or changed");
            Refuses(folder,"SHA-256",(url,path)=>File.WriteAllText(path,"corrupt"));
            Refuses(folder,"SHA-256",(url,path)=>{});
            foreach(var status in new[]{WebExceptionStatus.SecureChannelFailure,WebExceptionStatus.TrustFailure,
                                        WebExceptionStatus.Timeout,WebExceptionStatus.ProtocolError}){
                Refuses(folder,"загруз",(url,path)=>{throw new WebException(Detail+" "+url,status);});
            }
            Refuses(folder,"загруз",(url,path)=>{throw new IOException(Detail+" "+path);});
            Refuses(folder,"права записи",(url,path)=>{throw new WebException(Detail,new UnauthorizedAccessException(path));});
            Refuses(folder,"TLS",(url,path)=>{throw new WebException(Detail,WebExceptionStatus.SecureChannelFailure);});
            Console.WriteLine("10 package download checks passed");
        }finally{Directory.Delete(folder,true);}
    }
}
