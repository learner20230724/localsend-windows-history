using System;
using System.IO;
using System.Linq;
using System.Windows.Forms;
using System.Drawing;
class Receiver: Form {
  [STAThread] static void Main(){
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
    if (Environment.GetCommandLineArgs().Contains("text")) {
      var editor=new RichTextBox { Dock=DockStyle.Fill, EnableAutoDragDrop=true };
      editor.TextChanged+=(s,e)=>{
        if (editor.Text.Length==0) return;
        File.WriteAllText("text-result.txt",editor.Text);
        BeginInvoke(new Action(Close));
      };
      Controls.Add(editor);
    }
    var t=new Timer{Interval=12000};
    t.Tick+=(s,e)=>Close();t.Start();
  }
}
