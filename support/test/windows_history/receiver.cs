using System;
using System.IO;
using System.Linq;
using System.Windows.Forms;
using System.Drawing;
class Receiver: Form {
  [STAThread] static void Main(){
    if (Environment.GetCommandLineArgs().Contains("text")) {
      var editor = new System.Windows.Controls.TextBox {AcceptsReturn=true, AllowDrop=true};
      var win = new System.Windows.Window {Topmost=true, Left=5,Top=100, Width=265,Height=260,Title="Local drop test",Content=editor};
      editor.PreviewDragEnter+=(s,e)=>File.WriteAllText("formats.txt",String.Join(",",e.Data.GetFormats()));
      editor.TextChanged+=(s,e)=>{
        if(editor.Text.Length==0)return;
        File.WriteAllText("text-result.txt",editor.Text);
        win.Dispatcher.BeginInvoke(new Action(win.Close));
      };
      var timer=new System.Windows.Threading.DispatcherTimer{Interval=TimeSpan.FromSeconds(10)};
      timer.Tick+=(s,e)=>win.Close();
      timer.Start();
      win.ShowDialog();
      return;
    }
    Application.EnableVisualStyles();
    Application.Run(new Receiver());
  }
  Receiver(){
    Text="Local drop test"; Width=265; Height=260;
    TopMost=true; StartPosition=FormStartPosition.Manual;
    Left=5;Top=100;
    BackColor=Color.Teal;AllowDrop=true;
    DragEnter+=(s,e)=>{e.Effect=e.Data.GetDataPresent(DataFormats.FileDrop)?DragDropEffects.Copy:DragDropEffects.None;};
    DragDrop+=(s,e)=>{
      var list=(string[])e.Data.GetData(DataFormats.FileDrop);
      if(list!=null && list.All(p=>p.StartsWith(Path.GetFullPath("samples") + Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase) && File.Exists(p))){
        File.WriteAllLines("drop-result.txt",list.Select(p=>Path.GetFileName(p)).ToArray());
        BeginInvoke(new Action(Close));
      }
    };
    var t=new Timer{Interval=12000};
    t.Tick+=(s,e)=>Close();t.Start();
  }
}
