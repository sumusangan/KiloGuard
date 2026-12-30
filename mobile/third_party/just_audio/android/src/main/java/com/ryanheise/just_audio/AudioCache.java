package com.ryanheise.just_audio;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import androidx.media3.common.C;
import androidx.media3.database.StandaloneDatabaseProvider;
import androidx.media3.datasource.*;
import androidx.media3.datasource.cache.*;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.*;

import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;


// 临时播放和预加载共用限额缓存，离线任务只从此处读取。
final class AudioCache {
    private static final long MB = 1024L * 1024, LIMIT = 512 * MB;
    private static final ExecutorService control = Executors.newSingleThreadExecutor();
    private static final ExecutorService workers = Executors.newSingleThreadExecutor();
    private static final Handler main = new Handler(Looper.getMainLooper());
    private static SimpleCache store;
    private static final AtomicLong hits = new AtomicLong();
    static synchronized SimpleCache cache(Context context) {
        if (store == null) {
            Context app = context.getApplicationContext();
            store = new SimpleCache(new File(app.getCacheDir(), "kg-audio-v2"),
                new LeastRecentlyUsedCacheEvictor(LIMIT), new StandaloneDatabaseProvider(app));
        }
        return store;
    }

    private static CacheDataSource.Factory factory(SimpleCache c, DataSource.Factory source) {
        return new CacheDataSource.Factory().setCache(c).setUpstreamDataSourceFactory(source)
            .setCacheWriteDataSinkFactory(new CacheDataSink.Factory().setCache(c).setFragmentSize(2*MB));
    }

    static volatile Map<String,String> links=Collections.emptyMap();
    static DataSource.Factory playback(Context context, DataSource.Factory upstream) {
        DataSource.Factory stream = () -> factory(cache(context), upstream)
            .setCacheKeyFactory(spec->spec.uri.toString())
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
            // 直接统计播放器读取的缓存字节，不等待整次请求关闭，也不统计后台写入。
            .setCacheReadDataSourceFactory(new FileDataSource.Factory().setListener(new TransferListener() {
                public void onTransferInitializing(DataSource source, DataSpec spec, boolean network) {}
                public void onTransferStart(DataSource source, DataSpec spec, boolean network) {}
                public void onBytesTransferred(DataSource source, DataSpec spec, boolean network, int bytes) {
                    hits.addAndGet(bytes);
                }
                public void onTransferEnd(DataSource source, DataSpec spec, boolean network) {}
            })).createDataSource();
        return ()->new MediaNetwork.Ahead(Offline.readThrough(context,stream,hits));
    }

    static void resetPreview(){control.execute(()->{
        stopPreview();retryAt=0;lastFailure=null;
    });}
    private static long retryAt;
    private static String lastFailure;
    private static final AtomicLong offlineBytes=new AtomicLong();
    static void countOffline(int n){offlineBytes.addAndGet(n);}
    static void bind(Map<String,String> routes){
        links=routes;resetPreview();

    }

    private static volatile CacheWriter preview;
    private static volatile String previewUrl;
    static boolean previewing(String url) { return url.equals(previewUrl); }

    private static void stopPreview() {
        if (preview == null) return;
        preview.cancel();
        preview = null;
        previewUrl = null;
        main.post(Offline::previewEnded);
    }

    static void handle(Context context,MethodCall call,MethodChannel.Result result) {
        if("link".equals(call.method)){
            bind(new HashMap<>(call.<Map<String,String>>argument("ids")));
            result.success(null);return;
        }
        if (!Arrays.asList("status","pause","preview","clean").contains(call.method)) {
            Offline.handle(context,call,result);
            return;
        }
        control.execute(()->{
            SimpleCache c=cache(context);
            String url=call.argument("url");
            switch(call.method) {
                case "clean":
                    stopPreview();
                    List<String> keep=call.argument("keep");
                    for(String key:c.getKeys()) if(!keep.contains(key)) c.removeResource(key);
                    break;
                case "pause":
                    stopPreview();
                    break;
                case "preview":
                    if (url==null || !"https".equals(Uri.parse(url).getScheme()) ||
                        ((ConnectivityManager)context.getSystemService(Context.CONNECTIVITY_SERVICE)).isActiveNetworkMetered()){
                        main.post(()->result.success(false));return;
                    }
                    if(preview!=null&&!url.equals(previewUrl))stopPreview();
                    if(Offline.downloading(url) || preview!=null || (url.equals(lastFailure)&&android.os.SystemClock.elapsedRealtime()<retryAt)){
                        main.post(()->result.success(false));return;
                    }
                    long length=ContentMetadata.getContentLength(c.getContentMetadata(url));
                    Number hint=call.argument("bytes");
                    long target=hint==null?MB:Math.max(MB,Math.min(6*MB,hint.longValue()));
                    long goal=length>0?Math.min(length,target):target;
                    if(c.isCached(url,0,goal)||Offline.available(context,url,goal))break;
                    DataSpec spec=new DataSpec.Builder().setUri(url).setKey(url).setLength(goal).setFlags(DataSpec.FLAG_ALLOW_CACHE_FRAGMENTATION).build();
                    CacheWriter writer=new CacheWriter(factory(c,MediaNetwork.http())
                        .createDataSourceForDownloading(),spec,null,null);
                    preview=writer;
                    previewUrl=url;
                    workers.execute(()->{
                        try { writer.cache(); }
                        catch(IOException e) {control.execute(()->{
                            if(preview==writer){lastFailure=url;retryAt=android.os.SystemClock.elapsedRealtime()+5000;}
                        });}
                        finally { control.execute(()->{if(preview==writer)stopPreview();}); }
                    });
                    main.post(()->result.success(false));return;
                case "status":
                    List<String> urls=call.argument("urls");
                    Map<String,Object> info=new HashMap<>();
                    info.put("space",c.getCacheSpace());
                    info.put("hits",hits.get());
                    info.put("limit",LIMIT);
                    info.put("network",MediaNetwork.received.get());
                    info.put("offlineHits",offlineBytes.get());
                    info.put("target",MediaNetwork.stressed()?90:MediaNetwork.metered?25:45);
                    info.put("preloading",preview!=null);
                    for(String key:urls){
                        long lengthNow=ContentMetadata.getContentLength(c.getContentMetadata(key));
                        long bytes=c.getCachedBytes(key,0,Long.MAX_VALUE);
                        info.put(key,Arrays.asList(bytes,lengthNow,key.equals(previewUrl)?"preview":"idle"));
                    }
                    main.post(()->result.success(info));
                    return;
                default: main.post(result::notImplemented);return;
            }
            main.post(()->result.success(call.method.equals("preview")?Boolean.TRUE:null));
        });
    }
}
