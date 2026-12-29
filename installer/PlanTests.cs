using System;
static class PlanTests {
    static void Check(bool test){if(!test)throw new Exception("Unexpected installation plan");}
    static void Refuses(Func<string> action,string reason){
        try{action();}catch(InvalidOperationException e){Check(e.Message.Contains(reason));return;}
        throw new Exception("Expected refusal");
    }
    static void Main(){
        Check(InstallPlan.Options(false,false,false,false,"D",true)==" -Drive D -Desktop");
        Check(InstallPlan.Options(false,false,false,false,"C",false)==" -Drive C");
        Check(InstallPlan.Options(true,true,true,true,"",true)==" -Resume");
        Refuses(()=>InstallPlan.Options(true,false,true,false,"",true),"изменилось");
        Refuses(()=>InstallPlan.Options(false,true,true,true,"D",false),"изменилось");
        Refuses(()=>InstallPlan.Options(false,false,true,true,"D",false),"Папка сервера");
        Refuses(()=>InstallPlan.Options(false,false,false,true,"D",true),"другой диск");
        Refuses(()=>InstallPlan.Options(false,false,false,false,"",false),"NTFS");
        Console.WriteLine("8 installer checks passed");
    }
}
