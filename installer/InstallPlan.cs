using System;

internal static class InstallPlan {
    internal static string RequireVersion(bool powershell,string output){
        string name=powershell?"PowerShell":"Node.js";
        string prefix=powershell?"PowerShell ":"v";
        Version minimum=powershell?new Version(7,4):new Version(24,0);
        string value=(output??"").Trim();
        Version version;
        if(!value.StartsWith(prefix,StringComparison.Ordinal) ||
            !Version.TryParse(value.Substring(prefix.Length),out version) ||
            version.Build<0 || version.Revision>=0 || value!=prefix+version.ToString())
            throw new InvalidOperationException("Не удалось определить версию "+name+". Установите стабильную версию "+minimum+" или новее.");
        if(version<minimum)
            throw new InvalidOperationException("Обнаружен "+name+" "+version+". Обновите "+name+" до "+minimum+" или новее и снова откройте мастер.");
        return version.ToString();
    }

    // Resume uses the installed configuration. Never reuse the contents of the disabled fields.
    internal static string Options(bool resume,bool pending,bool installed,bool occupied,string disk,bool desktop){
        if(resume!=pending)
            throw new InvalidOperationException("Состояние установки изменилось. Закройте мастер и откройте его снова.");
        if(resume)return " -Resume";
        if(installed)
            throw new InvalidOperationException("Папка сервера уже существует. Проверьте состояние службы HyperPanel. Обновление поверх существующей установки пока недоступно. Не удаляйте данные вручную.");
        if(String.IsNullOrEmpty(disk)||disk[0]<'A'||disk[0]>'Z')
            throw new InvalidOperationException("Выберите локальный диск NTFS.");
        if(occupied)
            throw new InvalidOperationException("На диске "+disk[0]+": уже есть HyperPanelData. Выберите другой диск.");
        return " -Drive "+disk[0]+(desktop?" -Desktop":"");
    }
}
