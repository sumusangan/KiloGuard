package com.ryanheise.just_audio;

import android.content.Context;
import android.content.SharedPreferences;
import android.net.*;
import android.provider.DocumentsContract;
import androidx.media3.exoplayer.scheduler.Requirements;
import java.io.*;
import org.json.*;


import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import androidx.media3.database.StandaloneDatabaseProvider;
import androidx.media3.datasource.*;
import androidx.media3.datasource.cache.*;
import androidx.media3.exoplayer.offline.*;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;

// 管理器只在主线程调度。磁盘索引读取与扫描使用独立线程。
final class Offline {
    private static final Handler main = new Handler(Looper.getMainLooper());
    private static final ExecutorService reads = Executors.newSingleThreadExecutor();
    private static final ExecutorService transfers = Executors.newFixedThreadPool(2);
    private static DownloadManager manager;
    private static boolean playbackPriority;
    private static volatile String scheduledId;

    static boolean downloading(String url) {
        String id = scheduledId;
        return id != null && id.equals(AudioCache.links.get(url));
    }

    private static SimpleCache files;
    private static StandaloneDatabaseProvider db;

    private static synchronized SimpleCache files(Context app) {
        if (files == null) {
            db = new StandaloneDatabaseProvider(app);
            files = new SimpleCache(new File(app.getNoBackupFilesDir(), "offline-v1"),
                new NoOpCacheEvictor(), db);
        }
        return files;
    }

    static DataSource.Factory local(Context app, String id) {
        // 不设置上游，缺少片段时失败，绝不回源。
        return new CacheDataSource.Factory().setCache(files(app))
            .setCacheKeyFactory(spec -> id).setCacheWriteDataSinkFactory(null);
    }

    static boolean available(Context app,String url,long goal){
        String id=AudioCache.links.get(url);
        if(id==null)return false;
        SimpleCache disk=files(app);
        long length=ContentMetadata.getContentLength(disk.getContentMetadata(id));
        return disk.isCached(id,0,length>0?Math.min(length,goal):goal);
    }

    // 已下载片段先读离线库；缺口由临时缓存和网络补齐，不等待下载任务的写锁。
    static DataSource.Factory readThrough(Context app,DataSource.Factory stream,java.util.concurrent.atomic.AtomicLong hits){
        return new CacheDataSource.Factory().setCache(files(app))
            .setCacheKeyFactory(spec->AudioCache.links.getOrDefault(spec.uri.toString(),spec.uri.toString()))
            .setCacheWriteDataSinkFactory(null).setUpstreamDataSourceFactory(stream)
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
            .setCacheReadDataSourceFactory(new FileDataSource.Factory().setListener(new TransferListener(){
                public void onTransferInitializing(DataSource s,DataSpec d,boolean network){}
                public void onTransferStart(DataSource s,DataSpec d,boolean network){}
                public void onTransferEnd(DataSource s,DataSpec d,boolean network){}
                public void onBytesTransferred(DataSource s,DataSpec d,boolean network,int count){
                    hits.addAndGet(count);AudioCache.countOffline(count);
                }
            }));
    }

    private static Network lastNetwork;
    private static void updateNetwork(){
        Network active=net.getActiveNetwork();
        MediaNetwork.metered=net.isActiveNetworkMetered();
        if(MediaNetwork.metered)AudioCache.resetPreview();
        if(active!=null&&!active.equals(lastNetwork)){
            if(lastNetwork!=null)MediaNetwork.networkChanged();
            lastNetwork=active;
        }
        schedule();
    }
    private static SharedPreferences prefs;
    private static ConnectivityManager net;
    private static final List<String> order = new ArrayList<>();
    private static final Set<String> held = new HashSet<>();
    private static final ExecutorService exports = Executors.newSingleThreadExecutor();
    private static final String SUB = ".sub";

    private static String group(String id) {
        return id.endsWith(SUB) ? id.substring(0,id.length()-4) : id;
    }

    private static void saveOrder() {
        prefs.edit().putString("order",android.text.TextUtils.join(",",order))
            .putStringSet("held",new HashSet<>(held)).apply();
    }

    // 非零停止原因持久化。1 为手动暂停，2 为排队，3 为等待无线网络，4 为断网。
    static void previewEnded() {
        if (manager != null && net != null) schedule();
    }

    private static void schedule() {
        NetworkCapabilities caps = net.getNetworkCapabilities(net.getActiveNetwork());
        int blocked = caps == null || !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) ? 4 :
            prefs.getBoolean("wifi",false) && !caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ? 3 : 0;
        List<Download> pending = new ArrayList<>(manager.getCurrentDownloads());
        pending.removeIf(d -> d.state == Download.STATE_REMOVING);
        pending.sort(Comparator.comparingInt(d -> order.indexOf(group(d.request.id))));
        String first = null;
        for (Download d : pending) {
            String id = group(d.request.id);
            int reason = held.contains(id) ? 1 : id.startsWith("local-") ? 0 : blocked;
            if (reason == 0) {
                if (first == null) first = id;
                // 同一文件的预载正在填充缓存，提交后再让下载器复用这段数据。
                if (!first.equals(id) || AudioCache.previewing(d.request.uri.toString())) reason = 2;
            }
            if (reason != d.stopReason) manager.setStopReason(d.request.id,reason);
        }
        scheduledId = first;
    }

    private static void setup(Context app) {
        prefs = app.getSharedPreferences("download-settings",0);
        held.addAll(prefs.getStringSet("held",Collections.emptySet()));
        String sorted = prefs.getString("order","");
        if (!sorted.isEmpty()) order.addAll(Arrays.asList(sorted.split(",")));
        net = (ConnectivityManager)app.getSystemService(Context.CONNECTIVITY_SERVICE);
        lastNetwork=net.getActiveNetwork();MediaNetwork.metered=net.isActiveNetworkMetered();
        net.registerDefaultNetworkCallback(new ConnectivityManager.NetworkCallback(){
            @Override public void onLost(Network n){main.post(Offline::updateNetwork);}
            @Override public void onAvailable(Network n){main.post(Offline::updateNetwork);}
            @Override public void onCapabilitiesChanged(Network n, NetworkCapabilities c){main.post(Offline::updateNetwork);}
        });
        manager.addListener(new DownloadManager.Listener(){
            @Override public void onInitialized(DownloadManager dm){
                for (Download d:dm.getCurrentDownloads()) {
                    String id=group(d.request.id);
                    if(!order.contains(id)){
                        order.add(id);
                        if(d.stopReason==1) held.add(id);
                    }
                }
                saveOrder();
                schedule();
                if (!playbackPriority) dm.resumeDownloads();
            }
            @Override public void onDownloadChanged(DownloadManager dm,Download d,Exception failure){
                schedule();
                String id=d.request.id;
                if(d.state==Download.STATE_COMPLETED && !id.endsWith(SUB) && !id.startsWith("local-")
                    && !prefs.getString("tree","").isEmpty()) export(app,d);
            }
            @Override public void onDownloadRemoved(DownloadManager dm,Download d){
                if (d.request.id.startsWith("local-")) release(app,d.request.uri,1);
                schedule();
            }
        });
        manager.setRequirements(new Requirements(0));
        manager.setMinRetryCount(8);
    }

    private static void release(Context app,Uri uri,int flags){
        try{app.getContentResolver().releasePersistableUriPermission(uri,flags);}
        catch(SecurityException revoked){android.util.Log.i("KiloGuard","文件授权已失效");}
    }

    private static void export(Context app, Download d) {
        String id=d.request.id;
        String path=prefs.getString("tree","");
        prefs.edit().putString("copy:"+id,"正在另存").apply();
        exports.execute(()->{
            Uri doc=null;
            DataSource source=local(app,id).createDataSource();
            String status="已另存";
            try {
                Uri tree=Uri.parse(path);
                Uri parent=DocumentsContract.buildDocumentUriUsingTree(tree,DocumentsContract.getTreeDocumentId(tree));
                JSONArray meta=new JSONArray(new String(d.request.data,StandardCharsets.UTF_8));
                String ext=meta.optString(4,"bin");
                if(!ext.matches("[a-z0-9]{2,5}")) ext="bin";
                String mime=android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext);
                doc=DocumentsContract.createDocument(app.getContentResolver(),parent,mime==null?"application/octet-stream":mime,
                    "RJ"+meta.getInt(0)+"-"+meta.getInt(1)+"-"+id.substring(0,8)+"."+ext);
                if(doc==null)throw new IOException();
                long size=source.open(new DataSpec(d.request.uri));
                try(OutputStream out=app.getContentResolver().openOutputStream(doc)){
                    if(out==null)throw new IOException();
                    byte[] buf=new byte[65536];
                    int n;long count=0;
                    while((n=source.read(buf,0,buf.length))!=-1){out.write(buf,0,n);count+=n;}
                    if(count<=0 || size>=0 && count!=size) throw new IOException();
                }
            } catch(IOException|SecurityException|IllegalArgumentException|UnsupportedOperationException|JSONException e){
                status="另存失败";
                if(doc!=null)try{DocumentsContract.deleteDocument(app.getContentResolver(),doc);}
                catch(IOException|SecurityException|IllegalArgumentException|UnsupportedOperationException ignored){status="另存失败，请检查残留文件";}
            } finally {
                try{source.close();}catch(IOException e){status="另存失败";}
            }
            prefs.edit().putString("copy:"+id,status).apply();
        });
    }

    private static void enqueue(DownloadManager dm,String id,String url,String data) {
        dm.addDownload(new DownloadRequest.Builder(id,Uri.parse(url))
            .setMimeType("application/octet-stream").setCustomCacheKey(id)
            .setData(data.getBytes(StandardCharsets.UTF_8)).build(),2);
    }

    private static DownloadManager get(Context app) {
        if (manager == null) {
            SimpleCache disk = files(app);
            // 流缓存仅用于读取已有片段，离线文件独立写入，不占用流缓存配额。
            DataSource.Factory upstream = new CacheDataSource.Factory()
                .setCache(AudioCache.cache(app)).setCacheKeyFactory(spec -> spec.uri.toString())
                .setUpstreamDataSourceFactory(MediaNetwork.http())
                .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
                .setCacheWriteDataSinkFactory(null);
            manager = new DownloadManager(app, db, disk, new DefaultDataSource.Factory(app,upstream), transfers);
            manager.setMaxParallelDownloads(2);setup(app.getApplicationContext());
        }
        return manager;
    }

    static void handle(Context app, MethodCall call, MethodChannel.Result result) {
        DownloadManager dm = get(app);
        String id = call.argument("id");
        switch (call.method) {
            case "start": break;
            case "priority":
                playbackPriority = Boolean.TRUE.equals(call.argument("value"));
                if (playbackPriority) dm.pauseDownloads();
                else dm.resumeDownloads();
                break;
            case "library":
                boolean waiting=playbackPriority;
                List<String> rank=new ArrayList<>(order);
                DownloadIndex index = dm.getDownloadIndex();
                Map<String,Download> active = new HashMap<>();
                for (Download d : dm.getCurrentDownloads()) active.put(d.request.id, d);
                reads.execute(() -> {
                    List<Object> rows = new ArrayList<>();
                    try (DownloadCursor cursor = index.getDownloads()) {
                        while (cursor.moveToNext()) {
                            Download d = cursor.getDownload();
                            String key = d.request.id;
                            if(key.endsWith(SUB))continue;
                            Download sub=index.getDownload(key+SUB);
                            if (active.containsKey(key)) d = active.get(key);
                            long length = d.contentLength;
                            if (length <= 0) length = ContentMetadata.getContentLength(files.getContentMetadata(key));
                            long bytes = files.getCachedBytes(key, 0, Long.MAX_VALUE);
                            int state = waiting && d.state == Download.STATE_QUEUED ? 10 : d.state;
                            if (state == Download.STATE_COMPLETED && (length <= 0 || !files.isCached(key,0,length))) state = Download.STATE_FAILED;
                            if(state==Download.STATE_STOPPED && d.stopReason>1)
                                state=d.stopReason==2?0:d.stopReason+5;
                            rows.add(Arrays.asList(key,new String(d.request.data,StandardCharsets.UTF_8),
                                state,Math.max(bytes,state==Download.STATE_DOWNLOADING?d.getBytesDownloaded():0),length,
                                sub==null?-1:sub.state,rank.indexOf(key),prefs.getString("copy:"+key,"")));
                        }
                        List<Object> snapshot = Arrays.asList(AudioCache.cache(app).getCacheSpace(),files.getCacheSpace(),rows,prefs.getBoolean("wifi",false),prefs.getString("tree",""));
                        main.post(() -> result.success(snapshot));
                    } catch (IOException e) {
                        main.post(() -> result.error("index","无法读取离线索引",null));
                    }
                });
                return;
            case "wifi":
                prefs.edit().putBoolean("wifi",Boolean.TRUE.equals(call.argument("value"))).apply();
                schedule();break;
            case "tree":
                String old=prefs.getString("tree","");
                String tree=call.argument("uri");
                if(!old.isEmpty()&&!old.equals(tree))release(app,Uri.parse(old),3);
                prefs.edit().putString("tree",tree).apply();break;
            case "first":
                order.remove(id);order.add(0,id);saveOrder();schedule();break;
            case "add":
                String url = call.argument("url");
                String data = call.argument("data");
                String sub = call.argument("subtitle");
                if(url==null||id==null||data==null||
                    !("https".equals(Uri.parse(url).getScheme()) || id.startsWith("local-") && "content".equals(Uri.parse(url).getScheme()))){
                    result.error("url","不支持该下载地址",null);return;
                }
                if(!order.contains(id))order.add(id);
                held.remove(id);saveOrder();
                enqueue(dm,id,url,data);
                if(sub!=null && "https".equals(Uri.parse(sub).getScheme()))enqueue(dm,id+SUB,sub,call.argument("format"));
                if (!playbackPriority) dm.resumeDownloads();
                break;
            case "hold": held.add(id);saveOrder();schedule();break;
            case "resume":
            case "copy":
                DownloadIndex source = dm.getDownloadIndex();
                reads.execute(() -> {
                    try {
                        Download d = source.getDownload(id);
                        Download caption=source.getDownload(id+SUB);
                        main.post(() -> {
                            if (d == null || d.state == Download.STATE_REMOVING) {
                                result.error("missing","任务已移除",null);return;
                            }
                            if(call.method.equals("copy")){export(app,d);result.success(null);return;}
                            held.remove(id);saveOrder();
                            if(d.state==Download.STATE_FAILED || d.state==Download.STATE_COMPLETED && (caption==null||caption.state!=Download.STATE_FAILED))
                                dm.addDownload(d.request,2);
                            if(caption!=null && caption.state==Download.STATE_FAILED)dm.addDownload(caption.request,2);
                            schedule();if (!playbackPriority) dm.resumeDownloads();
                            result.success(null);
                        });
                    } catch (IOException e) {
                        main.post(() -> result.error("index","无法读取任务",null));
                    }
                });
                return;
            case "subtitle":
                reads.execute(()->{
                    DataSource ds=local(app,id+SUB).createDataSource();
                    try{
                        ds.open(new DataSpec(Uri.parse("kgoffline://local/"+id+SUB)));
                        ByteArrayOutputStream out=new ByteArrayOutputStream();
                        byte[] buf=new byte[8192];int n;
                        while((n=ds.read(buf,0,buf.length))!=-1){
                            if(out.size()+n>2097152)throw new IOException();
                            out.write(buf,0,n);
                        }
                        main.post(()->result.success(out.toByteArray()));
                    }catch(IOException e){main.post(()->result.error("subtitle","离线字幕读取失败",null));}
                    finally{try{ds.close();}catch(IOException e){android.util.Log.w("KiloGuard","关闭字幕失败");}}
                });return;
            case "remove":
                held.remove(id);order.remove(id);saveOrder();
                prefs.edit().remove("copy:"+id).apply();
                dm.removeDownload(id+SUB);dm.removeDownload(id);break;
            default: result.notImplemented();return;
        }
        result.success(null);
    }
}
