using System;
using System.IO;
using System.Net;
using System.Security.Cryptography;

internal sealed class PackageDownload {
    internal readonly string Name;
    readonly string url, digest;

    internal PackageDownload(string name,string url,string digest){
        Name=name;
        this.url=url;
        this.digest=digest;
    }

    internal string Download(string folder){
        string file=Path.Combine(folder,Path.GetFileName(url));
        using(var web=new WebClient())Fetch(Name,url,digest,file,web.DownloadFile);
        return file;
    }

    // Do not expose redirect URLs, proxy details, local paths or exception text.
    const string WriteHint="Проверьте место на диске и права записи, затем повторите попытку.";
    static string Hint(WebException error){
        if(error.Status==WebExceptionStatus.UnknownError &&
            (error.InnerException is IOException || error.InnerException is UnauthorizedAccessException))
            return WriteHint;
        switch(error.Status){
            case WebExceptionStatus.TrustFailure:
            case WebExceptionStatus.SecureChannelFailure:
                return "Не удалось установить защищённое соединение TLS. Проверьте дату и время Windows, обновления корневых сертификатов и настройки прокси. Повторите попытку.";
            case WebExceptionStatus.Timeout:
                return "Истекло время ожидания. Проверьте подключение к интернету и повторите попытку.";
            case WebExceptionStatus.ProtocolError:
                return "Сервер отклонил запрос. Проверьте доступность сайта поставщика и повторите попытку.";
            default:
                return "Проверьте доступ к интернету и настройки прокси. Повторите попытку.";
        }
    }

    internal static void Fetch(string name,string url,string digest,string file,Action<string,string> download){
        try{
            download(url,file);
        }catch(WebException ex){
            throw new InvalidOperationException(name+" · загрузка MSI. "+Hint(ex));
        }catch(Exception ex){
            if(!(ex is IOException || ex is UnauthorizedAccessException))throw;
            throw new InvalidOperationException(name+" · загрузка MSI. "+WriteHint);
        }
        string actual;
        try{
            using(var h=SHA256.Create())using(var f=File.OpenRead(file))
                actual=BitConverter.ToString(h.ComputeHash(f)).Replace("-","").ToLowerInvariant();
        }catch(Exception ex){
            if(!(ex is IOException || ex is UnauthorizedAccessException || ex is CryptographicException))throw;
            throw new InvalidOperationException(name+" · проверка SHA-256. Не удалось прочитать или проверить файл. Повторите загрузку.");
        }
        if(actual!=digest)
            throw new InvalidOperationException(name+" · проверка SHA-256. Контрольная сумма не совпала. Установка остановлена. Повторите загрузку из доверенной сети.");
    }
}
