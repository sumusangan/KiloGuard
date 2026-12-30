package com.ryanheise.just_audio;

import android.net.Uri;
import android.os.SystemClock;
import androidx.media3.common.C;
import androidx.media3.datasource.*;
import androidx.media3.datasource.okhttp.OkHttpDataSource;
import androidx.media3.exoplayer.DefaultLoadControl;
import androidx.media3.exoplayer.upstream.DefaultAllocator;
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy;
import java.io.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicLong;
import okhttp3.*;
import okio.Okio;
import okio.Pipe;

// 仅媒体请求共用此连接池。切换网络不干预 API、系统代理和其他应用。
final class MediaNetwork {
    // 同步请求收到响应头后便会从 Dispatcher 移除，响应体读完才真正释放连接。
    private static final Set<Call> openCalls=ConcurrentHashMap.newKeySet();
    private static final AtomicLong route=new AtomicLong();
    static final OkHttpClient client = new OkHttpClient.Builder()
        .eventListener(new okhttp3.EventListener(){
            @Override public void callStart(Call call){openCalls.add(call);}
            @Override public void callEnd(Call call){openCalls.remove(call);}
            @Override public void callFailed(Call call,IOException e){openCalls.remove(call);}
        })
        .connectTimeout(7,TimeUnit.SECONDS).readTimeout(9,TimeUnit.SECONDS)
        .followSslRedirects(false).retryOnConnectionFailure(true).build();
    static final AtomicLong received=new AtomicLong();
    static volatile long protectUntil;
    static volatile boolean metered=true;
    private static final TransferListener meter=new TransferListener(){
        public void onTransferInitializing(DataSource s,DataSpec d,boolean network){}
        public void onTransferStart(DataSource s,DataSpec d,boolean network){}
        public void onTransferEnd(DataSource s,DataSpec d,boolean network){}
        public void onBytesTransferred(DataSource s,DataSpec d,boolean network,int count){
            if(network)received.addAndGet(count);
        }
    };
    // 单次读取可能先后打开多个缓存缺口，仅中止当前读取持有的请求。
    private static final ThreadLocal<Ticket> active=new ThreadLocal<>();
    private static final class Ticket {
        private Call call;
        private boolean closed;
        synchronized void track(Call request){
            call=request;
            if(closed)request.cancel();
        }
        synchronized void stop(){
            closed=true;
            if(call!=null)call.cancel();
        }
    }
    static OkHttpDataSource.Factory http(){
        return new OkHttpDataSource.Factory(request->{
            Call call=client.newCall(request);
            Ticket ticket=active.get();
            if(ticket!=null)ticket.track(call);
            return call;
        }).setTransferListener(meter);
    }
    static boolean stressed(){return SystemClock.elapsedRealtime()<protectUntil;}
    static void networkChanged(){
        protectUntil=SystemClock.elapsedRealtime()+60000;
        Call[] stale=openCalls.toArray(new Call[0]);
        route.incrementAndGet();
        client.connectionPool().evictAll();
        for(Call call:stale)call.cancel();
        AudioCache.resetPreview();
    }
    static final class Retry extends DefaultLoadErrorHandlingPolicy {
        Retry(){super(12);}
        @Override public long getRetryDelayMsFor(LoadErrorInfo info){
            IOException e=info.exception;
            if(e instanceof HttpDataSource.InvalidResponseCodeException){
                int code=((HttpDataSource.InvalidResponseCodeException)e).responseCode;
                if(code<500 && code!=408 && code!=429)return C.TIME_UNSET;
            }
            long delay=super.getRetryDelayMsFor(info);
            if(delay==C.TIME_UNSET)return delay;
            protectUntil=SystemClock.elapsedRealtime()+60000;
            return Math.min(delay,3000);
        }
    }

    static final class Adaptive extends DefaultLoadControl {
        Adaptive(){
            super(new DefaultAllocator(true,C.DEFAULT_BUFFER_SEGMENT_SIZE),15000,120000,
                650,3000,32*1024*1024,false,5000,false);
        }
        @Override public boolean shouldContinueLoading(Parameters p){
            boolean load=super.shouldContinueLoading(p);
            if(!load)return false;
            // 负位置表示正在提前加载后续音轨。留足换曲时间，避免抢读下载器尚未提交的片段。
            if(p.playbackPositionUs < -12000000L * Math.max(1f,p.playbackSpeed)){
                int period=p.timeline.getIndexOfPeriod(p.mediaPeriodId.periodUid);
                if(period!=C.INDEX_UNSET){
                    int window=p.timeline.getPeriod(period,new androidx.media3.common.Timeline.Period()).windowIndex;
                    androidx.media3.common.MediaItem.LocalConfiguration item=p.timeline
                        .getWindow(window,new androidx.media3.common.Timeline.Window()).mediaItem.localConfiguration;
                    if(item!=null && Offline.downloading(item.uri.toString()))return false;
                }
            }
            long goal=stressed()?90000000L:metered?25000000L:45000000L;
            return p.bufferedDurationUs<goal*Math.max(1f,p.playbackSpeed);
        }
        @Override public boolean shouldStartPlayback(Parameters p){
            if(p.rebuffering)protectUntil=SystemClock.elapsedRealtime()+60000;
            return super.shouldStartPlayback(p);
        }
    }

    // 播放端只消费管道；工作线程连续读取分片并写入 Media3 缓存。
    // 每次 open 独享一条管道，拖动或切歌后旧请求无法向新音轨写数据。
    static final class Ahead implements DataSource {
        private static final ExecutorService workers=Executors.newFixedThreadPool(3);
        private final DataSource.Factory source;
        private final List<TransferListener> listeners=new ArrayList<>();
        private Session current;
        private DataSpec original;
        private long delivered,openedOn;
        private Uri uri;
        private Map<String,List<String>> headers=Collections.emptyMap();
        Ahead(DataSource.Factory source){this.source=source;}
        public void addTransferListener(TransferListener listener){listeners.add(listener);}
        public Uri getUri(){return uri;}
        public Map<String,List<String>> getResponseHeaders(){return headers;}
        public long open(DataSpec spec)throws IOException{
            original=spec;delivered=0;openedOn=route.get();
            DataSource data=source.createDataSource();
            for(TransferListener listener:listeners)data.addTransferListener(listener);
            long size;Ticket ticket=new Ticket();active.set(ticket);
            try{size=data.open(spec.buildUpon().setFlags(spec.flags|DataSpec.FLAG_ALLOW_CACHE_FRAGMENTATION).build());}
            catch(IOException|RuntimeException e){
                try{data.close();}catch(IOException close){e.addSuppressed(close);}
                throw e;
            }
            finally{active.remove();}
            uri=data.getUri();headers=data.getResponseHeaders();
            current=new Session(data,size,ticket);
            workers.execute(current);
            return size;
        }
        public int read(byte[] bytes,int offset,int length)throws IOException{
            if(length==0)return 0;
            while(true){
                Session s=current;
                int n=s.input.read(bytes,offset,length);
                if(n>0)delivered+=n;
                if(n>=0||s.error==null)return n;
                if(openedOn==route.get()||Thread.currentThread().isInterrupted())throw s.error;
                // 管道排空后按已交付的字节续读，每次网络变化至多重开一次。
                DataSpec remaining=original.subrange(delivered);
                close();
                open(remaining);
            }
        }
        public void close(){
            if(current!=null){current.pipe.cancel();current.ticket.stop();}
            current=null;uri=null;headers=Collections.emptyMap();
        }
        private static final class Session implements Runnable {
            final Pipe pipe=new Pipe((metered?1L:stressed()?6L:3L)*1024*1024);
            final InputStream input=Okio.buffer(pipe.source()).inputStream();
            final DataSource data;
            final long expected;
            volatile IOException error;
            final Ticket ticket;
            Session(DataSource data,long size,Ticket ticket){this.data=data;expected=size;this.ticket=ticket;}
            public void run(){
                try{
                    active.set(ticket);
                    OutputStream out=Okio.buffer(pipe.sink()).outputStream();
                    byte[] buf=new byte[32768];long total=0;
                    while(expected==C.LENGTH_UNSET||total<expected){
                        int n=data.read(buf,0,buf.length);
                        if(n==C.RESULT_END_OF_INPUT){
                            if(expected!=C.LENGTH_UNSET&&total<expected)throw new EOFException("音频传输提前结束");
                            break;
                        }
                        if(n>0){out.write(buf,0,n);out.flush();total+=n;}
                    }
                }catch(IOException e){error=e;}
                finally{
                    active.remove();
                    try{data.close();}catch(IOException e){if(error==null)error=e;}
                    try{pipe.sink().close();}catch(IOException e){if(error==null)error=e;}
                }
            }
        }
    }
}