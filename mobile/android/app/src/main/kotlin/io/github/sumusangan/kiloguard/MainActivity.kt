package io.github.sumusangan.kiloguard

import android.os.Bundle
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.view.WindowManager.LayoutParams.FLAG_SECURE
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    override fun onCreate(state: Bundle?) {
        window.addFlags(FLAG_SECURE)
        super.onCreate(state)
        if (android.os.Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
    }

    private var transfer: MethodChannel.Result? = null
    private var output: ByteArray? = null

    private fun document(reply: MethodChannel.Result, bytes: ByteArray?) {
        if (transfer != null) {
            reply.error("busy", "正在选择文件", null)
            return
        }
        val intent = Intent(if (bytes == null) Intent.ACTION_OPEN_DOCUMENT else Intent.ACTION_CREATE_DOCUMENT)
        intent.addCategory(Intent.CATEGORY_OPENABLE)
        intent.type = if (bytes == null) "*/*" else "application/json"
        if (bytes != null) intent.putExtra(Intent.EXTRA_TITLE, "kiloguard-backup.json")
        transfer = reply
        output = bytes
        try {
            startActivityForResult(intent, 913)
        } catch (e: android.content.ActivityNotFoundException) {
            transfer = null
            output = null
            reply.error("picker", "无法打开文件选择器", null)
        }
    }

    private fun completeDocument(uri: Uri?) {
        val reply = transfer ?: return
        val bytes = output
        transfer = null
        output = null
        if (uri == null) return reply.success(null)
        if (uri.scheme != "content") return reply.error("uri", "文件来源无效", null)
        Thread {
            try {
                val result: Any = if (bytes == null) {
                    val data = java.io.ByteArrayOutputStream()
                    contentResolver.openInputStream(uri)?.use { input ->
                        val buffer = ByteArray(16384)
                        while (true) {
                            val n = input.read(buffer)
                            if (n < 0) break
                            if (data.size() + n > 8388608) throw java.io.IOException("超出限制")
                            data.write(buffer, 0, n)
                        }
                    } ?: throw java.io.IOException()
                    data.toByteArray()
                } else {
                    contentResolver.openOutputStream(uri, "wt")?.use { it.write(bytes) }
                        ?: throw java.io.IOException()
                    true
                }
                runOnUiThread { reply.success(result) }
            } catch (e: java.io.IOException) {
                runOnUiThread { reply.error("io", "读写失败，请检查可用空间和文件大小（最大 8 MiB）", null) }
            } catch (e: SecurityException) {
                runOnUiThread { reply.error("denied","文件未授权",null) }
            } catch (e: IllegalArgumentException) {
                runOnUiThread { reply.error("invalid","不支持的文件来源",null) }
            }
        }.start()
    }

    private var pending: MethodChannel.Result? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == 913) {
            completeDocument(if (resultCode == RESULT_OK) data?.data else null)
            return
        }
        if(requestCode==912){
            finishAuth(resultCode==RESULT_OK)
            return
        }
        if (requestCode !in 910..911 || pending == null) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val reply = pending!!
        pending = null
        if (resultCode != RESULT_OK || data == null) {
            reply.success(null)
            return
        }
        val items = mutableSetOf<Uri>()
        data.data?.let { items.add(it) }
        data.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { items.add(it) }
        }
        Thread {
            try {
                val result = items.map { uri ->
                    val flags = if (requestCode == 910) Intent.FLAG_GRANT_READ_URI_PERMISSION else 3
                    contentResolver.takePersistableUriPermission(uri, flags)
                    val name = if (requestCode == 910) contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null,null,null)?.use {
                        if (it.moveToFirst()) it.getString(0) else null
                    } else null
                    listOf(uri.toString(), name ?: "本地音频")
                }
                runOnUiThread { reply.success(result) }
            } catch (e: SecurityException) {
                runOnUiThread { reply.error("permission","目录或文件未授权",null) }
            } catch (e: IllegalArgumentException) {
                runOnUiThread { reply.error("invalid","不支持此文件来源",null) }
            }
        }.start()
    }

    private var auth: MethodChannel.Result? = null
    private fun finishAuth(ok:Boolean){
        val reply=auth
        auth=null
        reply?.success(ok)
    }

    private fun verify(reply:MethodChannel.Result){
        val keyguard=getSystemService(android.app.KeyguardManager::class.java)
        if(auth!=null || !keyguard.isDeviceSecure){reply.success(false);return}
        auth=reply
        if(android.os.Build.VERSION.SDK_INT>=29){
            val prompt=android.hardware.biometrics.BiometricPrompt.Builder(this)
                .setTitle("验证身份").setDeviceCredentialAllowed(true).build()
            prompt.authenticate(android.os.CancellationSignal(),mainExecutor,
                object: android.hardware.biometrics.BiometricPrompt.AuthenticationCallback(){
                    override fun onAuthenticationSucceeded(result: android.hardware.biometrics.BiometricPrompt.AuthenticationResult){finishAuth(true)}
                    override fun onAuthenticationError(code:Int,description:CharSequence){finishAuth(false)}
                })
        }else{
            val intent=keyguard.createConfirmDeviceCredentialIntent("验证身份",null)
            if(intent!=null)startActivityForResult(intent,912) else finishAuth(false)
        }
    }
    private fun alias(name:String)=android.content.ComponentName(this,packageName+"."+name)
    private fun setAlias(quiet:Boolean){
        val pm=packageManager
        val on=android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_ENABLED
        val off=android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DISABLED
        val flags=android.content.pm.PackageManager.DONT_KILL_APP
        pm.setComponentEnabledSetting(alias(if(quiet)"Quiet" else "Launcher"),on,flags)
        pm.setComponentEnabledSetting(alias(if(quiet)"Launcher" else "Quiet"),off,flags)
    }
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "kiloguard/backup").setMethodCallHandler { call, reply ->
            when (call.method) {
                "save" -> document(reply, call.arguments as ByteArray)
                "open" -> document(reply, null)
                else -> reply.notImplemented()
            }
        }
        val prefs=getSharedPreferences("privacy",0)
        MethodChannel(engine.dartExecutor.binaryMessenger,"kiloguard/privacy").setMethodCallHandler { call, reply ->
            when(call.method){
                "read" -> reply.success(mapOf("lock" to prefs.getBoolean("lock",false),
                    "auto" to prefs.getBoolean("auto",false),"private" to prefs.getBoolean("private",false),
                    "delay" to prefs.getInt("delay",30),
                    "quiet" to (packageManager.getComponentEnabledSetting(alias("Quiet"))==1)))
                "verify" -> verify(reply)
                "quiet" -> { setAlias(call.arguments==true);reply.success(null) }
                "lock","auto","private" -> {prefs.edit().putBoolean(call.method,call.arguments==true).apply();reply.success(null)}
                "delay" -> {prefs.edit().putInt("delay",call.arguments as Int).apply();reply.success(null)}
                else -> reply.notImplemented()
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "kiloguard/documents").setMethodCallHandler { call, result ->
            if (pending != null) {
                result.error("busy","请先完成选择",null)
                return@setMethodCallHandler
            }
            val audio = call.method == "import"
            val intent = if (audio) Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                type = "audio/*"
                addCategory(Intent.CATEGORY_OPENABLE)
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true)
            } else Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
            pending = result
            try {
                startActivityForResult(intent, if (audio) 910 else 911)
            } catch (e: android.content.ActivityNotFoundException) {
                pending = null
                result.error("picker","系统文件选择器不可用",null)
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "kiloguard/screen").setMethodCallHandler { call, result ->
            if (call.method == "secure") {
                if (call.arguments == false && android.os.Build.VERSION.SDK_INT>=33) window.clearFlags(FLAG_SECURE) else window.addFlags(FLAG_SECURE)
                result.success(null)
            } else result.notImplemented()
        }
    }
}