package com.carriez.flutter_hbb.pad7fix;

import android.app.Activity;
import android.os.Bundle;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.Intent;
import android.provider.Settings;
import android.view.KeyEvent;
import android.widget.*;

/** Launcher settings for Android accessories. Captures only an explicitly requested binding. */
public final class InputSettings extends Activity {
    public static void open(Context context) {
        context.startActivity(new Intent(context, InputSettings.class));
    }
    static final String INVERT="reverse_vertical", ONLY="scroll_only", VPN="connect_tailscale";
    static final String WIN="win_binding", ESC="esc_binding";
    static final String SCREEN_INVERT="screen_reverse_vertical", CANVAS="canvas_priority";
    // Flutter reads the setting when gesture help opens and writes on a tap.
    public static Boolean canvasPriority(Context context, Boolean value) {
        SharedPreferences preferences = prefs(context);
        if (value != null) {
            preferences.edit().putBoolean(CANVAS, value).apply();
        }
        return preferences.getBoolean(CANVAS, false);
    }
    static boolean screenInverted(Context c) {
        SharedPreferences p=prefs(c);
        if (!p.contains(SCREEN_INVERT)) {
            p.edit().putBoolean(SCREEN_INVERT,!p.getBoolean(INVERT,true)).apply();
        }
        return p.getBoolean(SCREEN_INVERT,false);
    }
    static SharedPreferences prefs(Context c) { return c.getSharedPreferences("remote_input", MODE_PRIVATE); }
    private LinearLayout list;
    private String waiting;
    private TextView status;
    private Button win, esc;
    private int swallowUp = -1;

    @Override public void onCreate(Bundle b) {
        super.onCreate(b);
        setTitle("远控输入设置");
        ScrollView scroll=new ScrollView(this);
        list=new LinearLayout(this); list.setOrientation(LinearLayout.VERTICAL);
        int pad=(int)(16*getResources().getDisplayMetrics().density);
        list.setPadding(pad,pad,pad,pad); scroll.addView(list); setContentView(scroll);
        boolean screenDirection=screenInverted(this);
        option(INVERT,"反转鼠标和触摸板滚轮方向",true);
        option(SCREEN_INVERT,"反转触屏双指滚动方向",screenDirection);
        option(ONLY,"触摸板禁用系统识别的捏合缩放",true);
        option(VPN,"远控在前台时，VPN 断开后请求连接 Tailscale",false);
        Button vpn=button("打开系统 VPN 设置");
        vpn.setOnClickListener(v -> {
            try { startActivity(new Intent(Settings.ACTION_VPN_SETTINGS)); }
            catch (android.content.ActivityNotFoundException ex) { startActivity(new Intent(Settings.ACTION_SETTINGS)); }
        });
        win=button(""); esc=button(""); labels();
        win.setOnClickListener(v -> listen(WIN));
        esc.setOnClickListener(v -> listen(ESC));
        button("清除替代键").setOnClickListener(v -> {
            waiting=null; prefs(this).edit().remove(WIN).remove(ESC).apply(); labels(); status.setText("");
        });
        status=new TextView(this); list.addView(status);
    }
    private Button button(String text) { Button b=new Button(this); b.setText(text); list.addView(b); return b; }
    private void option(String key,String label,boolean def) {
        Switch s=new Switch(this); s.setText(label); s.setChecked(prefs(this).getBoolean(key,def));
        s.setOnCheckedChangeListener((v,on)->prefs(this).edit().putBoolean(key,on).apply()); list.addView(s);
    }
    private void listen(String target) {
        waiting=target; status.setText("请按一次希望绑定的实体键。可选 F 功能键或普通键。若系统先响应，可返回此页选另一键。");
    }
    private void labels() { label(win,WIN,"Win"); label(esc,ESC,"Esc"); }
    private void label(Button button,String key,String title) {
        int value=prefs(this).getInt(key,0);
        String name=value==0?"未绑定":value<0?"Scan "+(-value):KeyEvent.keyCodeToString(value);
        button.setText(title+" 替代键 · "+name);
    }
    static int identity(int code,int scan) { return code==KeyEvent.KEYCODE_UNKNOWN ? -scan : code; }
    @Override public boolean dispatchKeyEvent(KeyEvent e) {
        if (e.getAction()==KeyEvent.ACTION_UP && swallowUp==e.getKeyCode()) { swallowUp=-1; return true; }
        if (waiting!=null && e.getAction()==KeyEvent.ACTION_DOWN && SessionKeys.physical(e)) {
            if (e.getRepeatCount()!=0) return true;
            int id=identity(e.getKeyCode(),e.getScanCode());
            if (id==0 || KeyEvent.isModifierKey(e.getKeyCode())) {
                status.setText("请选择非修饰键，例如 F 功能键。"); return true;
            }
            SharedPreferences p=prefs(this);
            String other=WIN.equals(waiting)?ESC:WIN;
            if (p.getInt(other,0)==id) { status.setText("这个键已绑定到另一项，请换一个。"); return true; }
            p.edit().putInt(waiting,id).apply(); waiting=null; swallowUp=e.getKeyCode();
            labels(); status.setText("已保存。回到远控画面即可使用。"); return true;
        }
        return super.dispatchKeyEvent(e);
    }
}
