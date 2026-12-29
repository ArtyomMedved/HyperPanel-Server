using System;

internal static class InstallPlan {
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
