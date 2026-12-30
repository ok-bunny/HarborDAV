namespace HarborDAV;

// A move always stays on one volume and never replaces an existing path.
// Publish the metadata last. Until it succeeds, the originals remain recoverable.
internal sealed class FileChanges {
    readonly Stack<Action> undo=new();

    public static void Run(Action<FileChanges> apply) {
        var steps=new FileChanges();
        try { apply(steps); }
        catch(Exception failure) {
            List<Exception>? errors=null;
            while(steps.undo.TryPop(out var revert)) {
                try { revert(); }
                catch(Exception e) { (errors??=[failure]).Add(e); }
            }
            if(errors!=null) throw new AggregateException("文件操作未能完全回滚，请核对源文件、目标和临时备份。",errors);
            throw;
        }
    }

    public void Move(string from,string to) {
        var directory=Directory.Exists(from);
        void Rename(string a,string b) {
            if(directory) Directory.Move(a,b);
            else File.Move(a,b);
        }
        Rename(from,to);
        undo.Push(()=>Rename(to,from));
    }

    public void Set<T>(T before,T after,Action<T> write) {
        if(EqualityComparer<T>.Default.Equals(before,after)) return;
        write(after);
        undo.Push(()=>write(before));
    }
}
