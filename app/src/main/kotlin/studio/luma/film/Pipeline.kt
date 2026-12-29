package studio.luma.film

import android.content.ContentValues
import android.content.Context
import android.graphics.RectF
import android.graphics.Bitmap
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.net.Uri
import android.provider.MediaStore
import android.util.LruCache
import org.json.JSONArray
import java.io.File
import java.io.IOException
import java.util.Locale
import kotlin.math.roundToInt

data class Film(val id: Int, val name: String, val group: String, val cube: Int = id,
                val grain: Int = 0, val vignette: Int = 0, val offsets: Map<Int,Int> = emptyMap()) {
    val label: String get() = when(id) {
        101 -> "晴日 400"
        102 -> "夜闪 400"
        54 -> "经典 Chrome"
        51 -> "一次性直闪"
        52 -> "X-TRA 400"
        68 -> "千禧闪光"
        72 -> "Premium 400"
        73 -> "过期 Gold"
        74 -> "Eterna 漂白"
        else -> name.replace(Regex("^(Fujifilm|Fujicolor|Fuji|Kodak|Polaroid|Ilford|Agfa)[ -]"),"")
            .replace("Classic Negative","Classic Neg.").replace("Nostalgic-Negative","怀旧负片")
            .replace("Kodachrome","KChrome").replace("Superia Reala","Reala")
            .replace(" (Expired)","").replace(" Generic","").replace("E-100 GX Ektachrome 100","E-100 GX")
            .replace("Ektachrome 100 VS","E100 VS").replace("Lomography-Metropolis","Metropolis")
    }
    val credit get() = when {
        id==0 -> "无胶片效果"
        id in 101..102 -> "iCyan 自调 · 参考富士 QuickSnap\n以 Superia 色调为基础，叠加颗粒与暗角。非富士官方配方。"
        id>=101 -> "iCyan 自调 · 参考一次性相机"
        id>=51 -> "Emulsion Presets · 近似转译"
        else -> "RawTherapee · Film Simulation"
    }
}
class Library(context:Context) {
    val original=Film(0,"原片","")
    val films = buildList {
        add(original)
        // Offsets use the same units as the editor. Strength scales colour and texture together.
        add(Film(101,"晴日 400 · QuickSnap","一次性",11,33,24,mapOf(1 to 6,2 to 11,3 to -15,4 to 9,5 to 9,6 to 5,7 to -8,10 to 16)))
        add(Film(102,"夜闪 400 · QuickSnap","一次性",52,48,52,mapOf(1 to 11,2 to 17,3 to -20,4 to 6,6 to -8,7 to -10,10 to 12,15 to 70)))
        add(Film(103,"海岸 27","一次性",2,35,21,mapOf(1 to 8,2 to 7,4 to 16,5 to 12,6 to -12,7 to -9,10 to 23)))
        add(Film(104,"暖卷 800","一次性",61,42,36,mapOf(1 to 5,2 to 12,3 to -12,6 to 22,7 to 5,10 to 14)))
        for(file in listOf("rt","ep")){
            val list=JSONArray(context.assets.open("$file.json").bufferedReader().use{it.readText()})
            for(i in 0 until list.length()){
                val obj=list.getJSONObject(i)
                add(Film(obj.getInt("id"),obj.getString("name"),obj.getString("category"),
                    grain=obj.optInt("grain"),vignette=obj.optInt("vig"),offsets=when(obj.getInt("id")){51->mapOf(15 to 62);68->mapOf(15 to 46);else->emptyMap()}))
            }
        }
    }.associateBy { it.id }
    val groups=listOf("精选","一次性","富士","柯达","电影","拍立得","黑白","爱克发","实验","收藏")
    fun list(group:String,stars:Set<String>) = listOf(original) + when(group) {
        "精选" -> listOf(101,1,54,59,102,16,42,52,66,25,4,6,51,5).map { films.getValue(it) }
        "收藏" -> films.values.filter { it.id.toString() in stars }
        else -> films.values.filter { it.group==group }
    }
}

data class ExportedImages(val path:String,val uris:List<Uri>)

enum class Output(val title:String,val detail:String,val ext:String,val mime:String) {
    PNG16("PNG","16 位 · 无损","png","image/png"),
    TIFF("TIFF","16 位 · 无压缩","tif","image/tiff"),
    PNG8("PNG","8 位 · 无损","png","image/png"),
    JPEG("JPG","8 位 · 适合日常分享","jpg","image/jpeg"),
    ORIGINAL("原文件","逐字节复制 · 不含编辑","", "application/octet-stream")
}

// All native calls and disposal are serialized on the studio's worker.
class Pipeline(private val context: Context) : AutoCloseable {
    companion object { init { System.loadLibrary("luma") } }
    private external fun open(path:String,bitmap:Bitmap?,size:IntArray):Long
    private external fun camera(handle:Long):String
    private external fun release(handle:Long)
    private external fun regions(handle:Long,data:ByteArray)
    private external fun surface(handle:Long,lock:Boolean,data:ByteArray?)
    private external fun tile(handle:Long,params:FloatArray,cube:ByteArray?,left:Int,top:Int,output:Bitmap)
    private external fun draw(handle:Long,level:Int,params:FloatArray,cube:ByteArray?,output:Bitmap)
    private external fun savePart(handle:Long,x:Int,y:Int,w:Int,h:Int,path:String,format:Int,quality:Int)
    private external fun save(handle:Long,params:FloatArray,cube:ByteArray?,path:String,format:Int,quality:Int,layout:IntArray,overlay:Bitmap?)
    private var handle=0L
    private val tables= LruCache<Int,ByteArray>(7)
    var fingerprint=""
        private set
    val sourceBytes get()=source?.length() ?: 0L
    private var source:File?=null
    private var extension="jpg"
    private var dims=IntArray(8)
    val cameraRaw get()=extension !in listOf("jpg","jpeg","png","heic","heif","avif","webp","bmp")
    val width get()=dims[0]
    val height get()=dims[1]
    fun loadBoard(bitmap:Bitmap){
        close()
        handle=open("",bitmap,dims)
        check(handle!=0L)
        capture=Capture()
        marks=FloatArray(MARKS)
        coverage=null;cache=null;centers=emptyMap()
    }
    val resolution get()="${dims[0]} × ${dims[1]}"
    fun tiffMiB(g:Geometry):Long{
        val m=g.transform(dims[0],dims[1])
        return (m[0].toLong()*m[1].toLong()*6+1048575)/1048576
    }
    fun move(g:Geometry,dx:Float,dy:Float):Geometry {
        val m=g.transform(dims[0],dims[1])
        val limits=g.copy(x=100,y=100).transform(dims[0],dims[1])
        fun shift(i:Int,x:Int)=if(limits[i]-.5f<.0001f)x else
            (x-200f*(m[2*i]*dx+m[2*i+1]*dy)/(limits[i]-.5f)).roundToInt().coerceIn(-100,100)
        return g.copy(x=shift(2,g.x),y=shift(3,g.y))
    }
    val frames=Frames(context)
    var capture=Capture()
        private set
    fun mount(edit:Edit):Mount{
        val t=transform(edit)
        return frames.layout(t[0].toInt(),t[1].toInt(),edit.finish.frame)
    }
    var device=""
        private set
    var marks=FloatArray(MARKS)
    private var cache:MaskCache?=null
    var centers=emptyMap<Int,Dot>()
        private set
    fun transform(edit:Edit)=edit.geometry.transform(dims[0],dims[1])
    fun strokeWidth(edit:Edit,fraction:Float):Float{
        val m=transform(edit)
        val height=2*kotlin.math.hypot(m[5]*dims[0],m[7]*dims[1])
        return fraction*height*minOf(1f,m[0]/m[1])/minOf(dims[0],dims[1])
    }
    private var supplied=false
    private var frozen=emptyList<Retouch>()
    private fun prepare(edit:Edit){
        if(cache==null && (edit.masks.isNotEmpty() || portraitKeys.any{edit.levels[it]!=0} || edit.people.size>1)){
            val input=render(Edit(Film(0,"","")))
            try{ensureMasks(input)}finally{input.recycle()}
        }
        val protection=edit.brushes.filter{it.kind in 4..5}
        if(frozen!=protection){
            surface(handle,true,protection.protection(dims[0],dims[1]))
            frozen=protection
        }
        if(!supplied && (portraitKeys.any{edit.levels[it]!=0} || edit.people.size>1)){
            surface(handle,false,semantic)
            supplied=true
        }
        if(edit.masks.isEmpty()){centers=emptyMap();return}
        centers=requireNotNull(cache).prepare(edit){regions(handle,it)}
    }
    var coverage:List<Int>?=null
        private set
    fun copySource(file:File){ requireNotNull(source).copyTo(file) }
    var semantic:ByteArray?=null
        private set
    fun ensureMasks(input:Bitmap):List<Int> {
        coverage?.let{return it}
        val bytes=Segmenter.detect(context,input)
        cache=MaskCache(bytes,dims[0],dims[1],input)
        semantic=bytes
        return maskNames.indices.map{ k->
            val start=k*512*512
            var total=0L
            for(i in start until start+512*512) total+=bytes[i].toInt() and 255
            // A small pair of eyes can easily be below one per mille.
            if(total<255L*3)0 else maxOf(1,(total*1000/(512*512*255)).toInt())
        }.also{ coverage=it }
    }
    fun dimensions(g:Geometry):String {
        if(dims[0]==0)return ""
        val t=g.transform(dims[0],dims[1])
        return t[0].toInt().toString()+" × "+t[1].toInt()
    }
    private fun lut(f:Film):ByteArray? {
        if(f.cube==0) return null
        return tables.get(f.cube) ?: context.assets.open("film${f.cube}.lut").use{it.readBytes()}.also{tables.put(f.cube,it)}
    }
    fun load(uri:Uri?,name:String) {
        val digest=java.security.MessageDigest.getInstance("SHA-256")
        val f=File.createTempFile("input-", ".photo",context.cacheDir)
        try {
            val input=if(uri==null) context.assets.open("demo.jpg") else
                context.contentResolver.openInputStream(uri) ?: throw IOException("无法打开照片")
            input.use { stream -> f.outputStream().use { out ->
                val buf=ByteArray(128*1024)
                var total=0L
                while(true) {
                    val n=stream.read(buf)
                    if(n<0) break
                    total+=n
                    if(total>512L*1024*1024) throw IOException("文件超过 512 MB")
                    digest.update(buf,0,n)
                    out.write(buf,0,n)
                }
            } }
            val ext=name.substringAfterLast('.',"").lowercase(Locale.ROOT)
            val size=IntArray(8)
            val raw=ext !in listOf("jpg","jpeg","png","heic","heif","avif","webp","bmp")
            val bmp=if(raw) null else {
                val b=ImageDecoder.decodeBitmap(ImageDecoder.createSource(f)){ decoder,info,_ ->
                    if(info.size.width.toLong()*info.size.height>68000000) throw IOException("超过 6800 万像素")
                    decoder.allocator=ImageDecoder.ALLOCATOR_SOFTWARE
                    decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
                }
                if(b.config==Bitmap.Config.ARGB_8888) b else b.copy(Bitmap.Config.ARGB_8888,false).also{b.recycle()}
            }
            val next=try {open(f.path,bmp,size)} finally {bmp?.recycle()}
            check(next!=0L)
            close()
            handle=next
            dims=size
            extension=ext.takeIf{it.matches(Regex("[a-z0-9]{1,8}"))} ?: "raw"
            capture=Capture.read(f,camera(next))
            device=capture.camera
            source=f
            fingerprint=android.util.Base64.encodeToString(digest.digest(),android.util.Base64.NO_WRAP)
            marks=FloatArray(MARKS)
            coverage=null;cache=null;centers=emptyMap()
        } finally {
            if(source!=f) f.delete()
        }
    }
    fun render(edit:Edit,level:Int=1,overlay:Int=-1):Bitmap {
        check(handle!=0L)
        prepare(edit)
        val t=edit.geometry.transform(dims[0],dims[1],maxOf(dims[2*level],dims[2*level+1]))
        val b=Bitmap.createBitmap(t[0].toInt(),t[1].toInt(),Bitmap.Config.ARGB_8888)
        draw(handle,level,edit.params(marks,t,overlay),lut(edit.film),b)
        return b
    }
    fun inspect(edit:Edit,at:Dot,size:Int):Bitmap{
        prepare(edit)
        val t=transform(edit)
        val w=t[0].toInt();val h=t[1].toInt()
        val b=Bitmap.createBitmap(minOf(size,w),minOf(size,h),Bitmap.Config.ARGB_8888)
        val left=((at.x*w).toInt()-b.width/2).coerceIn(0,w-b.width)
        val top=((at.y*h).toInt()-b.height/2).coerceIn(0,h-b.height)
        tile(handle,edit.params(marks,t,-1),lut(edit.film),left,top,b)
        return b
    }
    fun detail(rect:RectF):Bitmap {
        check(handle!=0L)
        val w=rect.width()*dims[0];val h=rect.height()*dims[1]
        val scale=minOf(1f,896f/maxOf(w,h))
        val b=Bitmap.createBitmap((w*scale).roundToInt().coerceAtLeast(1),(h*scale).roundToInt().coerceAtLeast(1),Bitmap.Config.ARGB_8888)
        val m=floatArrayOf(b.width.toFloat(),b.height.toFloat(),rect.centerX(),rect.centerY(),
            rect.width()*.5f,0f,0f,rect.height()*.5f,0f,0f)
        draw(handle,0,Edit(Film(0,"","")).params(FloatArray(MARKS),m,-1),null,b)
        return b
    }
    fun findPortrait(base:Bitmap)=Portrait.find(context,base,::detail)
    fun encode(edit:Edit,format:Output,quality:Int,to:File) {
        check(handle!=0L)
        prepare(edit)
        if(format==Output.ORIGINAL) requireNotNull(source).copyTo(to,true)
        else {
            val m=mount(edit)
            val swatches=if(edit.finish.frame>=9){
                val sample=render(edit,3)
                try{Swatches(sample)}finally{sample.recycle()}
            }else null
            val overlay=frames.overlay(m,edit.finish,capture,swatches)
            try {
                save(handle,edit.params(marks,transform(edit),-1),lut(edit.film),to.path,format.ordinal,quality,
                    intArrayOf(m.w,m.h,m.left,m.top,m.background),overlay)
            }finally{overlay?.recycle()}
            if(edit.finish.keepExif && (format==Output.JPEG || format==Output.PNG8 || format==Output.PNG16))
                capture.write(to,m.w,m.h)
        }
    }
    fun encodePart(page:StripFrame,format:Output,quality:Int,to:File){
        require(format!=Output.ORIGINAL)
        check(handle!=0L)
        savePart(handle,page.x,page.y,page.width,page.height,to.path,format.ordinal,quality)
    }

    fun exportParts(pages:List<StripFrame>,format:Output,quality:Int,progress:(Int)->Unit):ExportedImages{
        require(pages.size in 2..9 && pages.zipWithNext().all{(left,right)->
            left.width==right.width && left.height==right.height && left.y==right.y && left.x+left.width==right.x
        })
        val stamp=System.currentTimeMillis()
        val folder=if(format==Output.TIFF)"Download/iCyanFilm" else "Pictures/iCyanFilm"
        val collection=if(format==Output.TIFF)MediaStore.Downloads.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val resolver=context.contentResolver
        val pending=ArrayList<Uri>()
        val tmp=File.createTempFile("split-",".tmp",context.cacheDir)
        try{
            // Newest first in most galleries. File names always sort left to right.
            for(i in pages.size downTo 1){
                progress(pages.size+1-i)
                val page=pages[i-1]
                encodePart(page,format,quality,tmp)
                val attrs=ContentValues().apply{
                    put(MediaStore.MediaColumns.DISPLAY_NAME,"iCyan_"+stamp+"_"+i.toString().padStart(2,'0')+"."+format.ext)
                    put(MediaStore.MediaColumns.MIME_TYPE,format.mime)
                    put(MediaStore.MediaColumns.RELATIVE_PATH,folder)
                    put(MediaStore.MediaColumns.IS_PENDING,1)
                    if(format!=Output.TIFF)put(MediaStore.Images.Media.DATE_TAKEN,stamp-i*1000L)
                }
                val uri=resolver.insert(collection,attrs) ?: throw IOException("无法创建分图")
                pending.add(uri)
                requireNotNull(resolver.openOutputStream(uri)).use{out->tmp.inputStream().use{it.copyTo(out,131072)}}
            }
            val ready=ContentValues().apply{put(MediaStore.MediaColumns.IS_PENDING,0)}
            for(uri in pending)check(resolver.update(uri,ready,null,null)==1){"无法保存分图"}
        }catch(t:Throwable){
            pending.forEach{uri->runCatching{resolver.delete(uri,null,null)}}
            throw t
        }finally{tmp.delete()}
        return ExportedImages(folder,pending.reversed())
    }

    fun export(edit:Edit,format:Output,quality:Int):ExportedImages {
        val original=format==Output.ORIGINAL
        val asDownload=original||format==Output.TIFF
        val folder=(if(asDownload) "Download" else "Pictures")+"/iCyanFilm"
        val filename="iCyan_${System.currentTimeMillis()}."+(if(original) extension else format.ext)
        val resolver=context.contentResolver
        val collection=if(asDownload) MediaStore.Downloads.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val attrs=ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME,filename)
            if(!original) put(MediaStore.MediaColumns.MIME_TYPE,format.mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH,folder)
            put(MediaStore.MediaColumns.IS_PENDING,1)
        }
        val tmp=File.createTempFile("render-",".tmp",context.cacheDir)
        try {
            if(!original) encode(edit,format,quality,tmp)
            val target=resolver.insert(collection,attrs) ?: throw IOException("无法创建导出文件")
            try {
                val file=if(original) requireNotNull(source) else tmp
                val stream=resolver.openOutputStream(target) ?: throw IOException("无法写入相册")
                stream.use{out->file.inputStream().use{it.copyTo(out,128*1024)}}
                attrs.clear()
                attrs.put(MediaStore.MediaColumns.IS_PENDING,0)
                if(resolver.update(target,attrs,null,null)!=1) throw IOException("无法保存文件")
                return ExportedImages(folder,listOf(target))
            } catch(t:Throwable) {
                resolver.delete(target,null,null)
                throw t
            }
        } finally { tmp.delete() }
    }
    override fun close() {
        supplied=false;frozen=emptyList();semantic=null;coverage=null;cache=null
        if(handle!=0L) release(handle)
        handle=0L
        source?.delete()
        source=null
    }
}

fun Pipeline.lensKey():String?{
    if(capture.lens.isBlank() || capture.camera.isBlank())return null
    return "optics/"+capture.camera+" / "+capture.lens+" / "+capture.fields["FocalLength"].orEmpty()
}
fun Pipeline.withLens(edit:Edit,prefs:android.content.SharedPreferences,auto:Boolean):Edit{
    val key=lensKey() ?: return edit
    if(auto && (!prefs.getBoolean("auto"+key,false) || !cameraRaw))return edit
    val data=prefs.getString(key,null)?.split(",")?.mapNotNull{it.toIntOrNull()} ?: return edit
    if(data.size!=5)return edit
    return listOf(98,99,100,115,116).zip(data).fold(edit){e,(i,v)->e.set(i,v)}
}
