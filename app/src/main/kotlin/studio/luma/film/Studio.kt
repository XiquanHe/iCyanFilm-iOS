package studio.luma.film

import android.app.*
import android.content.*
import android.content.res.Configuration
import android.graphics.*
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.*
import android.provider.OpenableColumns
import android.text.TextUtils
import android.view.*
import android.widget.*
import kotlin.math.*
import studio.luma.film.ToolPage.*
import java.util.Locale
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

private const val REQUEST_RECIPE=74

class StudioActivity:Activity() {
    private val worker=Executors.newSingleThreadExecutor()
    private val ticket=AtomicInteger()
    private val library by lazy { Library(this) }
    private lateinit var pipeline:Pipeline
    private val prefs by lazy { getSharedPreferences("studio",MODE_PRIVATE) }
    private val stars get()=prefs.getStringSet("stars",emptySet()).orEmpty()
    private val thumbPass=AtomicInteger()
    private val thumbnails=mutableMapOf<Int,Bitmap>()
    private val history=ArrayDeque<Edit>()
    private val future=ArrayDeque<Edit>()
    private var stateValue:Edit?=null
    private var edit:Edit
        get()=requireNotNull(stateValue)
        set(value){
            if(stateValue==value)return
            endComparison(resume=false)
            stateValue=value
            schedule()
        }
    private var prior:Edit?=null
    private var portrait:Portrait?=null
    private var loadingPortrait=false
    private var hasPhoto=false
    private var sample=true
    private var fileName=""
    private var cameraName=""
    private var resolution=""
    private var tab=1
    private var group="精选"
    private var parameter=1
    private var sourceNumber=0
    private var busyMessage=""
    private lateinit var picture:Picture
    private lateinit var busy:LinearLayout
    private lateinit var status:TextView
    private lateinit var bar:LinearLayout
    private lateinit var controls:LinearLayout
    private lateinit var tabs:LinearLayout
    private lateinit var category:HorizontalScrollView
    private lateinit var items:HorizontalScrollView
    private lateinit var editPane:LinearLayout
    private val labels=listOf("强度","曝光","对比度","高光","阴影","饱和度","色温","色调","颗粒","暗角","褪色","磨皮","瘦脸","亮眼","瘦身","直闪")
    private val glyphs=listOf(0,R.drawable.ic_sun,R.drawable.ic_contrast,R.drawable.ic_sun_dim,R.drawable.ic_moon,
        R.drawable.ic_palette,R.drawable.ic_thermometer,R.drawable.ic_droplet,R.drawable.ic_grid_3x3,
        R.drawable.ic_aperture,R.drawable.ic_blend,R.drawable.ic_wand_sparkles,R.drawable.ic_scan_face,
        R.drawable.ic_eye,R.drawable.ic_user_round,R.drawable.ic_zap)
    private val landscape get()=resources.configuration.orientation==Configuration.ORIENTATION_LANDSCAPE
    private var appearance=Appearance.SYSTEM
    private val lastConfig=Configuration()
    private var levelsCard:LevelsView?=null
    internal val folds by lazy {FoldMonitor(this){
        if(!isFinishing && !isDestroyed)refreshAppearance(resources.configuration,true)
    }}
    lateinit var palette:Tones
        private set
    private val dialogs=linkedMapOf<Dialog,()->Unit>()

    override fun onCreate(state:Bundle?) {
        lastConfig.setTo(resources.configuration)
        appearance=savedAppearance()
        palette=Tones(this,appearance.dark(resources.configuration))
        setTheme(palette.style)
        super.onCreate(state)
        palette.applyTo(window)
        updateTaskIcon()
        syncLauncherIcon(appearance,resources.configuration)
        pipeline=Pipeline(applicationContext)
        edit=Edit(library.original)
        if(Build.VERSION.SDK_INT>=33)onBackInvokedDispatcher.registerOnBackInvokedCallback(
            android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT){goBack(system=true)}
        // Let the system's themed launch window give way to the gallery itself.
        // Only the local index gates this frame, never thumbnail decoding.
        val content=window.decorView.requireViewById<ViewGroup>(android.R.id.content)
        content.viewTreeObserver.addOnPreDrawListener(object:ViewTreeObserver.OnPreDrawListener{
            override fun onPreDraw():Boolean{
                if(content.childCount==0 && !isFinishing && !isDestroyed)return false
                content.viewTreeObserver.removeOnPreDrawListener(this)
                return true
            }
        })
        gallery()
        worker.execute{PhotoShare.prune(applicationContext)}
    }
    private fun layout() {
        endComparison()
        val old=if(::picture.isInitialized) picture else null
        val oldScope=if(::scope.isInitialized)scope else null
        val page=col().apply { setBackgroundColor(tones.base) }
        val head=row().apply {pad(if(resources.configuration.screenWidthDp<360)8 else 16)}
        head.put(icon(R.drawable.ic_arrow_left,"返回画廊",tones.text,21,40).apply{setOnClickListener{goBack()}},40,40)
        val words=col().apply{
            put(label(project?.name ?: fileName,15,tones.text,true).apply{
                isSingleLine=true;ellipsize=TextUtils.TruncateAt.END;gravity=Gravity.CENTER_VERTICAL
            },FILL,23)
            savedStatus=label(when{saveError!=null->"保存失败";project?.edit!=edit->"保存中";else->"已自动保存"},11,tones.muted).apply{gravity=Gravity.CENTER_VERTICAL}
            put(savedStatus!!,FILL,17)
        }
        head.put(words,0,WRAP,1f)
        head.put(icon(R.drawable.ic_history,"历史调整",tones.text,21,40).apply{setOnClickListener{versions()}},40,40)
        head.put(icon(R.drawable.ic_settings,"设置",tones.text,20,38).apply{setOnClickListener{exportDialog(true)}},38,38)
        head.space(6)
        val save=row().apply{
            gravity=Gravity.CENTER
            background=tap(tones.action,18)
            put(icon(R.drawable.ic_download,"保存照片",tones.base,16,18),18,18)
            space(5);put(label("导出",14,tones.base,true))
            setOnClickListener { if(hasPhoto) printPage(defaultOutput,defaultQuality) }
            setOnLongClickListener { if(hasPhoto)exportDialog(false);true }
        }
        head.put(save,if(resources.configuration.screenWidthDp<360)66 else 79,35)
        page.put(head,FILL,if(landscape)42 else 46)
        val viewer=col()
        picture=Picture(this).apply {
            gridOpacity=prefs.getInt("gridOpacity",80)
            contentDescription="照片预览，双指缩放，长按查看原图"
            before=old?.before;after=old?.after
            if(old!=null)restoreViewport(old)
            moveCrop={dx,dy,end->
                val base=(prior ?: edit).geometry
                val moved=pipeline.move(base,dx,dy)
                if(prior!=null || moved!=base)change(edit.copy(geometry=moved),end)
            }
            background=round(Color.TRANSPARENT,9);clipToOutline=true
        }
        val photoBox=FrameLayout(this).apply{pad(4);addView(picture,FrameLayout.LayoutParams(FILL,FILL))}
        installOverlay(photoBox)
        scope=Scope(this,picture).apply{graph=oldScope?.graph;lens=oldScope?.lens}
        photoBox.addView(scope,FrameLayout.LayoutParams(FILL,FILL))
        val onMoved=picture.moved
        picture.moved={onMoved();scope.invalidate()}
        viewer.put(photoBox,FILL,0,1f)
        bar=row().apply{pad(8)}
        viewer.put(strip(bar).apply{isFillViewport=true},FILL,36)
        tabs=row()
        controls=col()
        editPane=col().apply {
            setBackgroundColor(tones.panel)
            put(controls,FILL,0,1f)
            put(View(this@StudioActivity).apply{setBackgroundColor(tones.divider)},FILL,1)
            put(tabs,FILL,49)
        }
        levelsCard=LevelsView(this,picture)
        page.workspace(viewer,editPane,200,260,extra=levelsCard)
        display(page)
        refresh()
    }
    private fun display(page:View){
        homeGallery=null
        val root=FrameLayout(this)
        if(Build.VERSION.SDK_INT>=35)root.setOnApplyWindowInsetsListener{v,wi->
            val b=wi.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            v.setPadding(b.left,b.top,b.right,b.bottom)
            WindowInsets.CONSUMED
        }
        root.addView(page,FrameLayout.LayoutParams(FILL,FILL))
        busy=col().apply {
            gravity=Gravity.CENTER;isClickable=true
            setBackgroundColor(tones.loadingBackground)
            put(ProgressBar(this@StudioActivity).apply{indeterminateTintList=android.content.res.ColorStateList.valueOf(tones.accent)},32,32)
            space(h=14)
            status=label(busyMessage,14,tones.text)
            put(status)
            visibility=if(busyMessage.isEmpty())View.GONE else View.VISIBLE
        }
        root.addView(busy,FrameLayout.LayoutParams(FILL,FILL))
        setContentView(root)
    }
    @Suppress("DEPRECATION")
    private fun updateTaskIcon(){
        val icon=if(tones.dark)R.drawable.launcher_night else R.drawable.launcher_day
        setTaskDescription(ActivityManager.TaskDescription(getString(R.string.app_name),icon,tones.base))
    }
    override fun onConfigurationChanged(newConfig:Configuration){
        super.onConfigurationChanged(newConfig)
        val changed=lastConfig.diff(newConfig)
        lastConfig.setTo(newConfig)
        val layoutChanged=(changed and android.content.pm.ActivityInfo.CONFIG_UI_MODE.inv())!=0
        if(layoutChanged || palette.dark!=appearance.dark(newConfig))refreshAppearance(newConfig,layoutChanged)
        else palette.applyTo(window)
    }

    private fun refreshAppearance(config:Configuration,relayout:Boolean=false){
        val dark=appearance.dark(config)
        val changed=palette.dark!=dark
        if(changed){
            palette=Tones(this,dark)
            setTheme(palette.style)
            updateTaskIcon()
        }
        palette.applyTo(window)
        // Rebind views only. Keep the source, preview, undo stack and in-flight edits.
        if(changed || relayout)when{
            pending!=null->confirmPage()
            picker!=null->{picker?.remember();showPicker()}
            collagePage!=null || stripPage!=null->showLayoutProject()
            atHome->gallery()
            else->{
                val pins=brush.pins
                layout()
                brush.pins=pins
            }
        }
        dialogs.toMap().forEach{(dialog,refresh)->if(dialog.isShowing)refresh()}
    }

    private fun infoBar() {
        bar.removeAllViews()
        val type=if(sample)"样片" else fileName.substringAfterLast('.', "照片").uppercase(Locale.ROOT).take(5)
        bar.put(label(type,10,if(sample) tones.muted else tones.accent,true).apply {pad(6);background=round(tones.raised,4)},WRAP,21)
        bar.space(9)
        bar.put(label(if(hasPhoto)outSize else "",12,tones.muted).apply{
            isSingleLine=true;ellipsize=TextUtils.TruncateAt.END;gravity=Gravity.CENTER_VERTICAL
            setOnClickListener { details() }
        },0,42,1f)
        fun action(res:Int,description:String,active:Boolean=true,click:()->Unit):ImageView {
            val b=icon(res,description,tones.text,20,40)
            b.alpha=if(active)1f else .3f
            if(active)b.setOnClickListener {click()}
            bar.put(b,40,40)
            return b
        }
        viewTools()
        action(R.drawable.ic_undo_2,"撤销",history.isNotEmpty()){
            future.addLast(edit);edit=history.removeLast();changed()
        }
        action(R.drawable.ic_redo_2,"重做",future.isNotEmpty()){
            history.addLast(edit);edit=future.removeLast();changed()
        }
        action(R.drawable.ic_rotate_ccw,"还原全部",edit!=Edit(library.original)){
            commit(Edit(library.original));picture.reset()
        }
        bar.space(5)
        bar.put(View(this).apply{setBackgroundColor(tones.divider)},1,16)
        bar.space(7)
        action(R.drawable.ic_columns_2,"按住对比原图"){}.setOnTouchListener { _,e->
            picture.comparing=e.actionMasked==MotionEvent.ACTION_DOWN || e.actionMasked==MotionEvent.ACTION_MOVE
            true
        }
    }
    private val archive by lazy {Archive(applicationContext,library)}
    private var project:Entry?=null
    private var presets=listOf<Entry>()
    private var portraitPresets=false
    private val inPortraitPresets get()=tab==5 && portraitPresets
    private var selection=0
    private var showMask=false
    private var original:Bitmap?=null
    private var comparison=Geometry()
    private var section=LIGHT
    private var band=0
    private var zone=0
    private var channel=0
    private var portraitNav=PortraitNavigation()
    // This state is transient. Project files only contain the actual adjustments.
    private val lastTools=mutableMapOf<ToolGroup,ToolPage>()
    private val lastParameters=mutableMapOf<ToolPage,Int>()
    private val stripOffsets=mutableMapOf<String,Int>()
    private val toolPage get()=if(tab==2)portraitNav.page ?: SHAPE else section
    private var transformTool=0
    private val hslColors=listOf(0xffed6267,0xfffc9d50,0xffffda68,0xff73c889,0xff54d4d1,0xff6999ed,0xffa582e8,0xffed81bd).map{it.toInt()}
    private val hslNames=listOf("红","橙","黄","绿","青","蓝","紫","洋红")
    private val names=mapOf(16 to "光感",17 to "氛围",18 to "去朦胧",19 to "清晰度",20 to "纹理",21 to "锐化",22 to "自然饱和",60 to "白色",61 to "黑色",
        56 to "眼神光样式",57 to "反光强度",58 to "美瞳样式",59 to "美瞳强度",
        71 to "左眼瞳孔横移",72 to "左眼瞳孔纵移",73 to "左眼虹膜大小",
        74 to "右眼瞳孔横移",75 to "右眼瞳孔纵移",76 to "右眼虹膜大小",
        62 to "眼睛大小",63 to "眼距",64 to "下颌",65 to "下巴",66 to "瘦鼻",
        67 to "瘦腰",68 to "瘦胳膊",69 to "瘦大腿",70 to "瘦小腿")
    private val extraIcons=mapOf(16 to R.drawable.ic_sparkles,17 to R.drawable.ic_sun_dim,
        18 to R.drawable.ic_cloud_fog,19 to R.drawable.ic_focus,20 to R.drawable.ic_grid_3x3,
        21 to R.drawable.ic_mountain,22 to R.drawable.ic_droplet,60 to R.drawable.ic_sun_dim,61 to R.drawable.ic_moon,
        62 to R.drawable.ic_scan_eye,63 to R.drawable.ic_move_horizontal,64 to R.drawable.ic_smile,
        65 to R.drawable.ic_move_vertical,66 to R.drawable.ic_crosshair,67 to R.drawable.ic_align_center_vertical,
        68 to R.drawable.ic_biceps_flexed,69 to R.drawable.ic_person_standing,70 to R.drawable.ic_footprints)
    private val layer get()=if(tab==3)selection else -1
    private val activeGrade get()=if(tab==2 && who>0)Grade(subjects().getOrNull(who)?.levels ?: defaults) else edit.layer(layer)
    private val outSize get()=pipeline.dimensions(edit.geometry)
    private fun toolName(id:Int)=names[id] ?: proNames[id] ?: labels.getOrNull(id) ?: "调整"

    private fun navigation() {
        tabs.removeAllViews()
        tabs.pad(6)
        val titles=listOf("胶片","调色","人像","蒙版","构图","预设")
        val ids=listOf(R.drawable.ic_film,R.drawable.ic_sliders_horizontal,R.drawable.ic_scan_face,
            R.drawable.ic_layers,R.drawable.ic_crop,R.drawable.ic_bookmark)
        for(i in listOf(1,3,4,2,5,0)){
            val tint=if(tab==i)tones.accent else tones.muted
            val button=col().apply{
                gravity=Gravity.CENTER
                background=tap()
                put(icon(ids[i],titles[i],tint,19,22),22,22);space(h=2)
                put(label(titles[i],12,tint,tab==i))
                setOnClickListener{
                    if(!hasPhoto || busyMessage.isNotEmpty())return@setOnClickListener
                    val redraw=showMask
                    showMask=false
                    if(tab!=i){
                        resetPointer()
                        painting=false
                        if(i==4)picture.reset()
                        tab=i
                        parameter=if(i==0)0 else lastParameters[toolPage] ?: -1
                    }
                    if(i==3 && pipeline.coverage==null){
                        identify{
                            selection=edit.masks.keys.minOrNull() ?: -1
                            showMask=false
                            refresh();render(false)
                        }
                    }else{
                        refresh()
                        if(redraw)render(false)
                    }
                    if(i==2 && portrait==null && edit.people.isEmpty())detect()
                }
            }
            tabs.put(button,0,FILL,1f)
        }
    }
    private fun refresh(){
        endComparison()
        thumbPass.incrementAndGet()
        if((tab==2 || inPortraitPresets) && who !in subjects().indices)who=0
        picture.grid=tab==4
        floatingControls();infoBar();navigation()
        controls.removeAllViews()
        when(tab){
            0->filmPanel()
            1->gradePanel()
            3->maskEditor()
            2->{portraitPanel();if(portrait==null && edit.people.isEmpty())detect()}
            4->framePanel()
            5->presetPanel()
        }
        bindScope()
    }
    private fun identify(done:(List<Int>)->Unit){
        val source=original ?: return
        val current=pipeline.coverage
        if(current!=null){done(current);return}
        waiting("正在本机识别人物与环境")
        worker.execute{
            try{
                val result=pipeline.ensureMasks(source)
                ui{waiting();done(result)}
            }catch(t:Throwable){ui{waiting();tab=1;refresh();notice("蒙版识别失败",t.message ?: "请重试")}}
        }
    }
    private fun change(next:Edit,end:Boolean){
        if(prior==null)prior=edit
        edit=next
        if(showMask && !painting){showMask=false;maskToggle?.setColorFilter(tones.muted)}
        if(end){
            prior?.let{if(it!=edit)remember(it)}
            prior=null
            controls.post { if(!isDestroyed && !atHome)refreshKeepingPosition() }
        }
        render(!end)
    }
    private fun LinearLayout.option(s:String,active:Boolean,click:()->Unit):TextView{
        return label(s,if(s.length==4)12 else 13,if(active)tones.accent else tones.muted,active).apply{
            isSingleLine=true
            gravity=Gravity.CENTER
            setAutoSizeTextTypeUniformWithConfiguration(10,if(s.length==4)12 else 13,1,android.util.TypedValue.COMPLEX_UNIT_SP)
            background=tap(if(active)tones.selected else 0,9)
            setOnClickListener{click()}
        }
    }
    private fun choices(options:List<String>,selected:Int,height:Int=40,onClick:(Int)->Unit){
        val r=row().apply{pad(10)}
        options.forEachIndexed{i,s->
            r.put(r.option(s,selected==i){onClick(i)},0,32,1f)
        }
        controls.put(r,FILL,height)
    }
    // A parameter tap rebuilds the controls. Keep a fully visible selection under
    // the finger and reveal a hidden selection (for example a search result).
    private fun HorizontalScrollView.restoreRow(key:String,active:View){
        addOnLayoutChangeListener{_,_,_,_,_,oldLeft,_,oldRight,_->
            if(oldRight-oldLeft==width)return@addOnLayoutChangeListener
            val end=maxOf(0,getChildAt(0).width-width)
            val x=(stripOffsets[key] ?: 0).coerceIn(0,end)
            val visible=active.left>=x && active.right<=x+width
            scrollTo(if(visible)x else ((active.left+active.right-width)/2).coerceIn(0,end),0)
            stripOffsets[key]=scrollX
        }
        setOnScrollChangeListener{_,x,_,_,_->if(isAttachedToWindow)stripOffsets[key]=x}
    }
    private fun scrollOptions(options:List<String>,selected:Int,height:Int=40,
                              actions:(LinearLayout.()->Unit)?=null,onClick:(Int)->Unit){
        val r=row().apply{pad(11)}
        val sc=strip(r)
        options.forEachIndexed{i,s->
            val button=r.option(s,selected==i){onClick(i)}.apply{pad(12)}
            r.put(button,WRAP,32)
            if(selected==i)sc.restoreRow("options/"+options.first(),button)
        }
        if(actions==null)controls.put(sc,FILL,height) else{
            val line=row()
            line.put(sc,0,FILL,1f)
            actions.invoke(line)
            controls.put(line,FILL,height)
        }
    }
    private fun LinearLayout.singleActions(title:String,changed:Boolean,restored:()->Edit){
        ParameterActions(this,title,true,
            {button->beginComparison(button,restored())},{button->endComparison(button)},
            {if(prior==null)commit(restored())}).enable(changed,changed)
    }
    private fun LinearLayout.levelActions(title:String,key:Int){
        singleActions(title,available(key) && activeGrade.levels[key]!=defaults[key]){
            modified(activeGrade.set(key,defaults[key]))
        }
    }
    private fun slider(title:String,value:Int,signed:Boolean=true,zero:Int=0,enabled:Boolean=true,spectrum:Boolean=false,
                       display:(Int)->String={it.toString()},off:Int=zero,trailing:View?=null,
                       applyValue:(Int)->Edit){
        val wheel=(tab==1 || tab==3) && !painting && section==TONING && zone!=3
        val narrow=wheel || resources.configuration.screenWidthDp<360
        val r=row().apply{pad(if(wheel)2 else if(narrow)6 else 10)}
        var current=value
        fun reset(){
            if(enabled && current!=zero && prior==null)commit(applyValue(zero))
        }
        val text=label(display(value),13,tones.accent,true).apply{
            typeface=Typeface.MONOSPACE
            fitControl(10)
            if(enabled)setOnLongClickListener{
                input(title+"  ·  "+(if(signed)"−100" else "0")+" 至 100",current.toString()){raw->
                    val n=raw.toIntOrNull()
                    if(n==null)message("请输入整数")else commit(applyValue(n.coerceIn(if(signed)-100 else 0,100)))
                };true
            }
            if(enabled)setOnClickListener{reset()}
        }
        val d=Dial(this).apply{
            this.signed=signed;this.value=value;this.spectrum=spectrum
            contentDescription=title
            isEnabled=enabled
        }
        val titleWidth=if(wheel)37 else (title.length*14+4).coerceIn(35,if(narrow)55 else 66)
        r.put(label(title,13,tones.text,true).fitControl(10),titleWidth,FILL)
        r.put(d,0,FILL,1f)
        r.put(text,if(wheel)37 else if(narrow)47 else 53,FILL)
        val actions=ParameterActions(r,title,narrow,
            {button->beginComparison(button,applyValue(off))},{button->endComparison(button)},::reset)
        actions.enable(enabled && value!=off,enabled && value!=zero)
        d.change={v,end->
            current=v
            text.text=display(v)
            actions.enable(enabled && v!=off,enabled && v!=zero)
            change(applyValue(v),end)
        }
        if(trailing!=null)r.put(trailing,34,FILL)
        if(!enabled)r.alpha=.45f
        if(tab==0)controls.put(r,FILL,40) else controls.put(r,FILL,0,1f)
    }
    private fun gradeSlider(key:Int,title:String=toolName(key),signed:Boolean=bilateral(key),angle:Boolean=key==102){
        slider(title,activeGrade.levels[key],signed || (layer<0 && edit.film.id!=0 && key in listOf(8,9,15)),enabled=available(key),spectrum=angle,display={v->
            gradeValue(key,v,signed,angle)
        }){v->modified(activeGrade.set(key,v))}
    }
    private fun toolStrip(numbers:List<Int>){
        val page=toolPage
        if(parameter !in numbers || !available(parameter))
            parameter=numbers.firstOrNull{available(it)} ?: numbers.first()
        lastParameters[page]=parameter
        val r=row().apply{pad(7)}
        val sc=strip(r).apply{isFillViewport=true}
        for(i in numbers){
            val active=parameter==i
            val tint=if(active)tones.accent else tones.text
            val name=toolName(i)
            val cell=col().apply{
                gravity=Gravity.CENTER
                isSelected=active
                val glyph=icon(extraIcons[i] ?: glyphs.getOrNull(i) ?: proIcon(i),name,tint,18,32)
                glyph.background=round(if(active)tones.selected else tones.raised,16)
                put(glyph,32,32);space(h=2)
                put(label(name+if(activeGrade.levels[i]!=0)" ·" else "",12,tint).apply{
                    isSingleLine=true
                    setAutoSizeTextTypeUniformWithConfiguration(10,12,1,android.util.TypedValue.COMPLEX_UNIT_SP)
                },FILL,16)
                if(!available(i))alpha=.35f
                background=tap()
                setOnClickListener{
                    if(available(i)){parameter=i;refresh()}
                    else message(when(i){
                        13,62->"需要至少一只清晰睁开的眼睛"
                        63->"需要同时看清双眼"
                        14,67->"需要看清肩部和髋部"
                        68->"需要看清肘部和手臂"
                        69->"需要看清髋部和膝盖"
                        70->"需要看清膝盖和脚踝"
                        else->"需要清晰的人脸"
                    })
                }
            }
            previewOnly(cell){modified(activeGrade.set(i,0))}
            r.put(cell,maxOf(55,12*name.length+14),FILL,1f)
            if(active)sc.restoreRow("parameter/$page",cell)
        }
        controls.put(sc,FILL,if(controls.childCount>1)54 else 68)
        gradeSlider(parameter)
    }
    private lateinit var floating:LinearLayout
    private lateinit var brush:BrushSurface
    private lateinit var handles:MaskHandles
    private var brushSize=28
    private var brushFlow=100
    private var skinBrush=false
    private var brushOp=MaskOp.ADD
    private var painting=false
    private var editStep=-1
    private var beforeEdges=-1
    private var maskToggle:ImageView?=null
    private var floatX=-1f
    private var floatY=-1f
    private fun installOverlay(box:FrameLayout){
        brush=BrushSurface(this).apply{
            image=picture
            select={id->selection=id;showMask=true;refresh();render(false)}
            finish={path->
                val g=edit.masks[selection]
                if(g!=null){
                    val area=g.region(selection)
                    val stroke=MaskStep(MaskTool.BRUSH,brushOp,path.map(::sourceAt),
                        width=maskWidth(path[path.size/2],fraction),flow=brushFlow,skin=skinBrush)
                    areaChange(g.copy(area=area.append(stroke)),showMask)
                }
            }
        }
        handles=MaskHandles(this,picture,::sourceAt,::screenAt).apply{
            hint={message(it)}
            sample={s,p->sampleMask(s,p)}
            update={s,end->
                edit.masks[selection]?.let{g->
                    val area=g.region(selection)
                    if(editStep in area.steps.indices){
                        val next=area.copy(steps=area.steps.replacing(editStep,s))
                        change(edit.update(selection,g.copy(area=next)),end)
                    }
                }
            }
        }
        picture.moved={brush.invalidate();handles.invalidate()}
        box.addView(brush,FrameLayout.LayoutParams(FILL,FILL))
        box.addView(handles,FrameLayout.LayoutParams(FILL,FILL))
        floating=row().apply{
            background=round(tones.floating,20)
            pad(4)
            elevation=dp(3).toFloat()
        }
        box.addView(floating,FrameLayout.LayoutParams(WRAP,dp(38)))
    }
    private fun dragButton(v:View,click:()->Unit){
        var startX=0f;var startY=0f;var ox=0f;var oy=0f;var moved=false
        v.setOnClickListener{click()}
        v.setOnTouchListener{_,e->
            when(e.actionMasked){
                MotionEvent.ACTION_DOWN->{startX=e.rawX;startY=e.rawY;ox=floating.x;oy=floating.y;moved=false}
                MotionEvent.ACTION_MOVE->{
                    val dx=e.rawX-startX;val dy=e.rawY-startY
                    if(kotlin.math.hypot(dx,dy)>dp(4))moved=true
                    if(moved){
                        val box=floating.parent as View
                        floating.x=(ox+dx).coerceIn(0f,maxOf(0f,(box.width-floating.width).toFloat()))
                        floating.y=(oy+dy).coerceIn(0f,maxOf(0f,(box.height-floating.height).toFloat()))
                        floatX=floating.x/box.width;floatY=floating.y/box.height
                    }
                }
                MotionEvent.ACTION_UP->if(!moved)v.performClick()
            }
            true
        }
    }
    private fun floatingControls(){
        if((inPortraitPresets || (tab==2 && portraitNav.page?.family!=ToolFamily.MANUAL)) && hasPhoto && subjects().size>1){
            brush.visibility=View.GONE
            handles.visibility=View.GONE
            floating.visibility=View.VISIBLE
            floating.removeAllViews()
            val switch=label("人物 "+(who+1)+" / "+subjects().size,13,tones.accent,true)
            switch.contentDescription="切换人物，当前第"+(who+1)+"位"
            dragButton(switch){switchPerson((who+1)%subjects().size)}
            floating.put(switch,84,FILL)
            positionFloating()
            return
        }
        val visible=tab==3 && hasPhoto
        floating.visibility=if(visible)View.VISIBLE else View.GONE
        brush.visibility=floating.visibility
        if(!visible){handles.visibility=View.GONE;return}
        if(selection !in edit.masks)selection=edit.masks.keys.minOrNull() ?: -1
        val g=edit.masks[selection]
        if(g==null){painting=false;showMask=false;brush.pins=emptyMap()}
        val step=if(painting)g?.region(selection)?.steps?.getOrNull(editStep) else null
        if(painting && editStep>=0 && (step==null || step.tool in listOf(MaskTool.INVERT,MaskTool.AUTO,MaskTool.BRUSH))){
            painting=false;editStep=-1
        }
        brush.active=selection;brush.erase=brushOp==MaskOp.SUBTRACT;brush.painting=painting
        brush.fraction=.012f+.27f*brushSize/100f
        handles.bind(step?.takeIf{painting && it.tool!=MaskTool.DEPTH},pipeline.width,pipeline.height)
        if(painting && editStep!=-1 || loupe!=null)brush.visibility=View.GONE
        if(loupe!=null)handles.visibility=View.GONE
        floating.removeAllViews()
        val main=label(if(g==null)"＋ 蒙版" else "蒙版 "+(selection+1)+"  ▾",13,tones.accent,true)
        dragButton(main){if(g==null)addArea(false) else maskMenu()}
        floating.put(main,70,FILL)
        if(g!=null){
            val toggle=icon(R.drawable.ic_layers,"显示选区",if(showMask)tones.accent else tones.text,18,34)
            maskToggle=toggle
            dragButton(toggle){showMask=!showMask;floatingControls();render(false)}
            floating.put(toggle,34,34)
            val enable=icon(if(g.enabled)R.drawable.ic_eye else R.drawable.ic_eye_off,
                if(g.enabled)"暂停当前蒙版调色" else "应用当前蒙版调色",if(g.enabled)tones.accent else tones.muted,19,34)
            dragButton(enable){areaChange(g.copy(enabled=!g.enabled),false)}
            floating.put(enable,34,34)
            val plus=icon(R.drawable.ic_plus,"新建蒙版",tones.text,18,34)
            dragButton(plus){addArea(false)}
            floating.put(plus,34,34)
        }
        positionFloating()
    }
    private fun positionFloating(){
        floating.post{
            val box=floating.parent as? View ?: return@post
            val right=maxOf(0f,box.width-floating.width-dp(18).toFloat())
            val bottom=maxOf(0f,box.height-floating.height-dp(6).toFloat())
            floating.x=if(floatX<0)right else (floatX*box.width).coerceIn(0f,right)
            floating.y=if(floatY<0)dp(12).toFloat() else (floatY*box.height).coerceIn(0f,bottom)
        }
    }
    private fun areaChange(g:Grade,preview:Boolean){
        val next=edit.update(selection,g)
        if(next!=edit){remember(edit);edit=next}
        showMask=preview
        refresh();render(false)
    }
    private fun emptyLayer():Int?=(0 until MAX_MASKS).firstOrNull{it !in edit.masks}.also{
        if(it==null)message("每张照片可建 "+MAX_MASKS+" 个蒙版")
    }
    // A color picked in HSL is already in source RGB.
    private fun colorMask(rgb:Int){
        val id=emptyLayer() ?: return
        identify{
            resetPointer();tab=3;selection=id;painting=true;editStep=0
            val s=MaskStep(MaskTool.COLOR,color=rgb)
            areaChange(Grade(area=Area(steps=listOf(s))),true)
        }
    }
    private fun sampleMask(s:MaskStep,p:Dot):MaskStep{
        val b=original ?: return s
        val x=(p.x*b.width).toInt().coerceIn(0,b.width-1)
        val y=(p.y*b.height).toInt().coerceIn(0,b.height-1)
        var r=0;var g=0;var blue=0;var n=0
        for(v in maxOf(y-1,0)..minOf(y+1,b.height-1))for(u in maxOf(x-1,0)..minOf(x+1,b.width-1)){
            val c=b.getPixel(u,v)
            r+=Color.red(c);g+=Color.green(c);blue+=Color.blue(c);n++
        }
        r/=n;g/=n;blue/=n
        val sampled=s.copy(points=listOf(p),color=Color.rgb(r,g,blue))
        if(!s.tool.range)return sampled
        val top=maxOf(r,g,blue)
        val v=if(s.tool==MaskTool.SATURATION)100*(top-minOf(r,g,blue))/maxOf(1,top)
              else ((54*r+183*g+19*blue)/652.8f).toInt()
        return sampled.copy(low=(v-10).coerceAtLeast(0),high=(v+10).coerceAtMost(100))
    }
    // Derive the local source scale from the same projection as mask touches.
    // A brush still has one diameter, evaluated at the middle of the stroke.
    private fun maskWidth(p:Dot,fraction:Float):Float{
        if(edit.levels[98]==0 && edit.geometry.horizontal==0 && edit.geometry.vertical==0)
            return pipeline.strokeWidth(edit,fraction)
        val t=pipeline.transform(edit)
        val short=minOf(t[0],t[1])
        val w=pipeline.width;val h=pipeline.height
        val center=sourceAt(p)
        fun offset(q:Dot)=kotlin.math.hypot((q.x-center.x)*w,(q.y-center.y)*h)
        val dx=offset(sourceAt(Dot(p.x+.001f*short/t[0],p.y)))
        val dy=offset(sourceAt(Dot(p.x,p.y+.001f*short/t[1])))
        return (fraction*500f*(dx+dy)/minOf(w,h)).coerceIn(.0001f,2f)
    }
    private fun draft(tool:MaskTool,op:MaskOp):MaskStep{
        val mid=Dot(.5f,.5f)
        val center=sourceAt(mid)
        val s=MaskStep(tool,op)
        return when(tool){
            MaskTool.LINEAR->s.copy(points=listOf(sourceAt(Dot(.5f,.32f)),sourceAt(Dot(.5f,.68f))))
            MaskTool.RADIAL->s.copy(points=listOf(center,sourceAt(Dot(.78f,.5f))),softness=65)
            MaskTool.POINT,MaskTool.COLOR->sampleMask(s.copy(width=maskWidth(mid,.25f)),center)
            MaskTool.LUMA,MaskTool.SATURATION,MaskTool.DEPTH->s.copy(low=50)
            else->s
        }
    }
    private fun LinearLayout.maskGrid(items:List<String>,columns:Int=3,selected:Int=-1,choose:(Int)->Unit){
        for(rowIds in items.indices.chunked(columns)){
            val r=row()
            for(i in 0 until columns){
                val k=rowIds.getOrNull(i)
                if(i>0)r.space(w=6)
                if(k==null){r.space(weight=1f);continue}
                val active=k==selected
                val b=label(items[k],13,if(active)tones.accent else tones.text,true).apply{
                    maxLines=2
                    setAutoSizeTextTypeUniformWithConfiguration(10,13,1,android.util.TypedValue.COMPLEX_UNIT_SP)
                    background=tap(if(active)tones.selected else tones.raised,11)
                    setOnClickListener{choose(k)}
                }
                r.put(b,0,FILL,1f)
            }
            put(r,FILL,42);space(h=6)
        }
    }
    private fun LinearLayout.maskHeading(title:String){
        put(label(title,12,tones.muted,true).apply{gravity=Gravity.CENTER_VERTICAL},FILL,32)
    }
    private fun painter(op:MaskOp,flow:Int=100){
        resetPointer();handles.discard()
        brushOp=op;skinBrush=false;brushFlow=flow
        editStep=-1;painting=true
    }
    private fun addArea(append:Boolean,op:MaskOp=MaskOp.ADD){
        val id=if(append)selection else emptyLayer() ?: return
        val g=edit.masks[id] ?: Grade(area=Area())
        val area=g.region(id)
        sheet(if(append)op.label+"范围 · 蒙版 "+(id+1) else "新建蒙版"){dlg->
            val tools=listOf(MaskTool.BRUSH,MaskTool.LASSO,MaskTool.POLYGON,MaskTool.LINEAR,MaskTool.RADIAL,
                MaskTool.POINT,MaskTool.COLOR,MaskTool.LUMA,MaskTool.SATURATION,MaskTool.DEPTH)
            val quick=if(append)emptyList() else listOf("减淡笔","加深笔")
            maskGrid(tools.map{it.label}+quick){k->
                dlg.dismiss();selection=id
                val tool=tools.getOrNull(k)
                when(tool){
                    null->{
                        painter(MaskOp.ADD,30)
                        // Build up the effect with successive strokes. Start with the
                        // real image rather than the red mask overlay.
                        areaChange(g.set(1,if(k==tools.size)18 else -18),false)
                    }
                    MaskTool.BRUSH->{painter(op);areaChange(g,true)}
                    else->{
                        resetPointer();handles.discard();painting=true;editStep=area.steps.size
                        areaChange(g.copy(area=area.append(draft(tool,op))),true)
                    }
                }
            }
            val coverage=pipeline.coverage
            fun choicesFor(title:String,ids:List<Int>){
                maskHeading(title)
                val options=ids.map{i->
                    val amount=coverage?.getOrNull(i) ?: 0
                    val suffix=when{
                        i in area.auto && op==MaskOp.ADD && area.steps.isEmpty()->"点按移除"
                        amount==0->"未识别"
                        amount==1->"≤ 0.2%"
                        else->String.format(Locale.US,"约 %.1f%%",amount*.1)
                    }
                    maskNames[i]+"\n"+suffix
                }
                maskGrid(options){idx->
                    val i=ids[idx]
                    val remove=i in area.auto && op==MaskOp.ADD && area.steps.isEmpty()
                    if(!remove && (coverage?.getOrNull(i) ?: 0)==0){
                        message("未找到明显区域，可尝试手动涂抹");return@maskGrid
                    }
                    val updated=when{
                        remove->area.copy(auto=area.auto-i)
                        op==MaskOp.ADD && area.strokes.isEmpty() && area.steps.isEmpty()->
                            area.copy(auto=area.auto+i,feather=if(!append && i in 9..11)0 else area.feather)
                        else->area.append(MaskStep(MaskTool.AUTO,op,category=i))
                    }
                    dlg.dismiss();selection=id;painting=false
                    areaChange(g.copy(area=updated),true)
                }
            }
            choicesFor("人物与细节",listOf(4,0,1,6,7,8,9,10,11))
            choicesFor("场景",listOf(5,2,3,12,13,14))
            paragraph("自动选区在本机生成。牙齿按口腔内的亮色估算。景深根据人物、天空和画面位置估算远近。")
        }
    }
    private fun maskMenu()=sheet("蒙版图层"){dlg->
        val g=edit.masks[selection] ?: return@sheet
        val area=g.region(selection)
        maskGrid(listOf("添加范围","减去范围","相交范围","反选"),4){i->
            dlg.dismiss()
            if(i<3)addArea(true,MaskOp.values()[i])
            else{
                painting=false
                val next=if(area.steps.lastOrNull()?.tool==MaskTool.INVERT)area.copy(steps=area.steps.dropLast(1))
                    else area.append(MaskStep(MaskTool.INVERT))
                areaChange(g.copy(area=next),true)
            }
        }
        maskGrid(listOf("画笔、羽化与强度","管理范围"),2){i->
            dlg.dismiss()
            if(i==0){painter(MaskOp.ADD);showMask=true;refresh();render(false)}
            else ranges()
        }
        maskHeading("点选切换图层 · 眼睛开关可暂停调色")
        for((id,grade) in edit.masks.toSortedMap()){
            val r=row().apply{
                pad(12);background=tap(if(id==selection)tones.selected else tones.raised)
                put(label((id+1).toString()+"   "+grade.region(id).title,14,if(id==selection)tones.accent else tones.text,true).apply{
                    isSingleLine=true;ellipsize=TextUtils.TruncateAt.END;gravity=Gravity.CENTER_VERTICAL
                },0,FILL,1f)
                put(label(if(grade.enabled)grade.opacity.toString()+"%" else "已暂停",12,tones.muted))
                setOnClickListener{dlg.dismiss();selection=id;painting=false;showMask=true;refresh();render(false)}
            }
            put(r,FILL,42);space(h=6)
        }
        put(label("删除当前蒙版",14,tones.muted).apply{
            setOnClickListener{dlg.dismiss();painting=false;commit(edit.copy(masks=edit.masks-selection))}
        },FILL,42)
    }
    private fun ranges()=sheet("管理范围 · 蒙版 "+(selection+1)){dlg->
        val g=edit.masks[selection] ?: return@sheet
        val area=g.region(selection)
        paragraph("自上而下依次运算。点按带有「调整」的范围可重新设置。")
        fun entry(name:String,index:Int?,remove:()->Area){
            val r=row()
            r.put(label(name,14,tones.text,true).apply{gravity=Gravity.CENTER_VERTICAL},0,FILL,1f)
            if(index!=null)r.put(label("调整",14,tones.accent,true).apply{
                setOnClickListener{
                    dlg.dismiss();resetPointer();handles.discard();editStep=index;painting=true;showMask=true;refresh();render(false)
                }
            },55,FILL)
            r.put(label("移除",13,tones.muted).apply{
                setOnClickListener{dlg.dismiss();painting=false;areaChange(g.copy(area=remove()),true)}
            },52,FILL)
            put(r,FILL,42)
        }
        for(i in area.auto)entry(maskNames[i],null){area.copy(auto=area.auto-i)}
        if(area.strokes.isNotEmpty())entry("画笔 · "+area.strokes.size+" 笔",null){area.copy(strokes=emptyList())}
        area.steps.forEachIndexed{k,s->
            val prefix=if(s.tool==MaskTool.INVERT)"" else s.op.label+" · "
            val index=when(s.tool){MaskTool.AUTO,MaskTool.BRUSH,MaskTool.INVERT->null;else->k}
            entry(prefix+s.title,index){area.copy(steps=area.steps.toMutableList().also{it.removeAt(k)})}
        }
    }
    private fun maskEditor(){
        val g=edit.masks[selection]
        if(g==null){
            controls.put(label("蒙版调色",15,tones.text,true),FILL,36)
            controls.put(label("选择人物、环境或颜色，用渐变和画笔精修。\n每个图层可独立调色。",13,tones.muted).apply{setLineSpacing(dp(5).toFloat(),1f)},FILL,0,1f)
            val r=row().apply{pad(18,4)}
            r.put(label("＋  新建蒙版",15,tones.base,true).apply{background=tap(tones.action,22);setOnClickListener{addArea(false)}},FILL,44)
            controls.put(r,FILL,51)
        }else if(!painting)gradePanel()
        else{
            val area=g.region(selection)
            val s=area.steps.getOrNull(editStep)
            when{
                editStep==-2->edgePanel(g,area)
                s==null->brushPanel(g,area)
                else->shapePanel(g,area,s)
            }
        }
    }
    private fun finishMask(){
        painting=false;showMask=false;handles.discard();refresh();render(false)
    }
    private fun featherSlider(g:Grade,area:Area){
        val initial=if(g.area==null || (area.auto.firstOrNull() ?: -1) in 9..11)0 else Area().feather
        slider("边缘羽化",area.feather,false,initial){v->edit.update(selection,g.copy(area=area.copy(feather=v)))}
    }
    private fun edgeSliders(g:Grade,area:Area){
        featherSlider(g,area)
        slider("边缘优化",area.refine,false){v->edit.update(selection,g.copy(area=area.copy(refine=v)))}
        slider("蒙版强度",g.opacity,false,100){v->edit.update(selection,g.copy(opacity=v))}
    }
    private fun edgePanel(g:Grade,area:Area){
        val back=beforeEdges.takeIf{it in area.steps.indices} ?: -1
        choices(listOf(if(back<0)"画笔" else "返回选区","羽化强度","添加范围","完成"),1,35){k->
            when(k){
                0->{editStep=back;refresh()}
                2->addArea(true)
                3->finishMask()
            }
        }
        edgeSliders(g,area)
    }
    private fun brushPanel(g:Grade,area:Area){
        choices(listOf("画笔","橡皮","相交","边缘","添加范围","完成"),brushOp.ordinal,35){k->
            when(k){
                3->{beforeEdges=-1;editStep=-2;refresh()}
                4->addArea(true)
                5->finishMask()
                else->{brushOp=MaskOp.values()[k];refresh()}
            }
        }
        fun dial(title:String,initial:Int,onChange:(Int)->Unit){
            val r=row().apply{pad(16)}
            val text=label(initial.toString(),13,tones.accent)
            r.put(label(title,13,tones.text,true),61,FILL)
            r.put(Dial(this).apply{
                value=initial;contentDescription=title
                change={v,_->onChange(v);text.text=v.toString()}
            },0,FILL,1f)
            r.put(text,56,FILL);controls.put(r,FILL,0,1f)
        }
        dial("笔刷大小",brushSize){brushSize=it;brush.fraction=.012f+.27f*it/100f}
        if(brushOp==MaskOp.ADD){
            dial("笔刷流量",brushFlow){brushFlow=it}
            choices(listOf("全图涂抹","仅限皮肤"),if(skinBrush)1 else 0,34){i->
                if(i==1 && pipeline.coverage?.let{it[0]+it[6]}==0){message("没有识别到皮肤");return@choices}
                skinBrush=i==1;refresh()
            }
        }else{
            featherSlider(g,area)
            controls.put(label(if(brushOp==MaskOp.INTERSECT)"只留下和当前笔迹重叠的部分" else "橡皮擦除范围 · 支持撤销",12,tones.muted),FILL,28)
        }
    }
    private fun shapePanel(g:Grade,area:Area,s:MaskStep){
        val tool=s.tool
        val poly=tool==MaskTool.POLYGON
        val commands=if(poly)listOf("撤回点","闭合","完成") else listOf(if(tool==MaskTool.LINEAR)"反向渐变" else "重设选区","羽化强度","完成")
        choices(commands,if(poly)-1 else 0,35){i->
            when(i){
                0->if(poly)handles.back() else{
                    val next=if(tool==MaskTool.LINEAR)s.copy(points=s.points.reversed()) else draft(tool,s.op)
                    areaChange(g.copy(area=area.copy(steps=area.steps.replacing(editStep,next))),true)
                }
                1->if(poly)handles.closePath() else {beforeEdges=editStep;editStep=-2;refresh()}
                2->if(!tool.path || handles.closePath())finishMask()
            }
        }
        fun updated(step:MaskStep)=edit.update(selection,g.copy(area=area.copy(steps=area.steps.replacing(editStep,step))))
        val hint=when(tool){
            MaskTool.LINEAR->"从浓到淡拖动，点「反向渐变」交换两端"
            MaskTool.RADIAL->"拖动中心和外点调整位置、角度与大小"
            MaskTool.POINT->"点按取色，双指缩放控制点范围"
            MaskTool.COLOR->"点按原片取色 · "+String.format(Locale.US,"#%06X",s.color and 0xffffff)
            MaskTool.DEPTH->"0 远 → 100 近 · 根据人物及构图估计"
            MaskTool.LASSO->"在图片上绘制封闭选区，松手自动闭合"
            MaskTool.POLYGON->"依次点按顶点，点首点或「闭合」完成选区"
            else->"拖动滑杆设定区间，或点按照片取样"
        }
        when{
            tool.range->{
                slider("下限",s.low,false){updated(s.copy(low=minOf(it,s.high)))}
                slider("上限",s.high,false,100){updated(s.copy(high=maxOf(it,s.low)))}
            }
            tool==MaskTool.COLOR || tool==MaskTool.POINT->{
                slider("容差",s.tolerance,false,26){updated(s.copy(tolerance=it))}
                if(tool==MaskTool.POINT)slider("半径",(s.width*100).toInt().coerceIn(1,100),false,25){updated(s.copy(width=maxOf(.01f,it*.01f)))}
            }
            tool==MaskTool.RADIAL->slider("短轴比例",s.aspect,false,100){updated(s.copy(aspect=maxOf(1,it)))}
            else->edgeSliders(g,area)
        }
        if(!tool.path && tool!=MaskTool.LINEAR)slider("过渡",s.softness,false,if(tool==MaskTool.RADIAL)65 else 35){updated(s.copy(softness=it))}
        controls.put(label(hint,11,tones.muted),FILL,19)
    }
    private lateinit var scope:Scope
    private var histogram=false
    private var warnings=0
    private var loupe:Dot?=null
    private var mode=""
    private class Comparison(val owner:View,val state:Edit,val graph:Distribution?,val lens:Bitmap?,
                             val resumePreview:Boolean)
    private var temporary:Comparison?=null
    private var subtool=0
    private fun resetPointer(){
        mode="";subtool=0;clone=null
        endComparison()
        if(::scope.isInitialized)scope.lens=null
        loupe=null
    }
    private fun viewTools(){
        bar.put(icon(R.drawable.ic_activity,"直方图与曝光警示",if(histogram)tones.accent else tones.text,19,34).apply{
            setOnClickListener{
                histogram=!histogram
                if(histogram)message("点直方图左侧看暗部，右侧看高光")
                refresh();render(false)
            }
            setOnLongClickListener{
                notice("成片直方图","统计当前预览的 RGB 分布。左侧开启暗部警示，蓝色为全黑，浅青为单通道触底。右侧开启高光警示，红色为全白，橙色为单通道触顶。此处无法判断 RAW 的传感器是否溢出。");true
            }
        },34,35)
        bar.put(label("1:1",12,if(loupe!=null)tones.accent else tones.text,true).apply{
            background=tap()
            setOnClickListener{
                if(loupe==null){mode="";loupe=Dot(.5f,.5f)}else{loupe=null;scope.lens=null}
                refresh();render(false)
            }
        },35,35)
    }
    private fun bindScope(){
        scope.apply{
            histogram=this@StudioActivity.histogram
            tool=false;selectOnly=false;points=emptyMap();lines=emptyList();guide=""
            brushRadius=0f;lockMarks=emptyList();showHeight=false
            warning={left->warnings=warnings xor (if(left)1 else 2);render(false)}
            low=warnings and 1!=0;high=warnings and 2!=0
            hit={_,_,_->}
            if(loupe!=null){
                guide="点照片检查导出像素  ·  再点 1:1 退出";tool=true
                hit={p,a,_->if(a==MotionEvent.ACTION_UP){loupe=p;render(false)}}
            }else if(mode in listOf("灰点","选色","落点","取色蒙版","八色")){
                tool=true;guide="点照片"+mode+"  ·  再点工具取消"
                var x0=0f;var start=0;var rgb=0
                hit={p,a,_->
                    if(a==MotionEvent.ACTION_DOWN){
                        rgb=sampleColor(p);x0=p.x
                        if(mode=="八色" || mode=="选色"){
                            val hsv=FloatArray(3);Color.colorToHSV(rgb,hsv)
                            band=listOf(0,30,60,120,180,240,276,322).indices.minBy{j->
                                val delta=abs(hsv[0]-listOf(0,30,60,120,180,240,276,322)[j]);minOf(delta,360-delta)
                            }
                            start=activeGrade.levels[if(mode=="八色")32+band*3 else 108]
                            if(mode=="选色")change(modified(activeGrade.set(102,(hsv[0]/3.6f).roundToInt())),false)
                        }
                    }
                    val finish=a==MotionEvent.ACTION_UP || a==MotionEvent.ACTION_CANCEL
                    if(mode=="八色" || mode=="选色"){
                        val key=if(mode=="八色")32+band*3 else 108
                        if(a!=MotionEvent.ACTION_DOWN)change(modified(activeGrade.set(key,(start+(p.x-x0)*180).roundToInt().coerceIn(-100,100))),finish)
                    }
                    if(finish){
                        val action=mode;mode="";refresh()
                        when(action){
                            "灰点"->balance(rgb)
                            "取色蒙版"->colorMask(rgb)
                            "落点"->{
                                val x=when(channel){
                                    1->Color.red(rgb);2->Color.green(rgb);3->Color.blue(rgb)
                                    else->(54*Color.red(rgb)+183*Color.green(rgb)+19*Color.blue(rgb))/256
                                }
                                curveValues(x)
                            }
                        }
                    }
                }
            }else if(tab==2)bindRetouch()
            invalidate()
        }
    }
    private fun sampleColor(p:Dot):Int{
        val b=original ?: return Color.GRAY
        val point=sourceAt(p)
        var r=0;var g=0;var blue=0
        for(i in -2..2)for(j in -2..2){
            val rgb=b.getPixel((point.x*b.width+i).toInt().coerceIn(0,b.width-1),(point.y*b.height+j).toInt().coerceIn(0,b.height-1))
            r+=Color.red(rgb);g+=Color.green(rgb);blue+=Color.blue(rgb)
        }
        return Color.rgb(r/25,g/25,blue/25)
    }
    private fun balance(sample:Int?){
        val b=original ?: return
        var r=0.0;var g=0.0;var blue=0.0
        fun measure(c:Int){
            val a=Color.red(c);val v=Color.green(c);val z=Color.blue(c)
            if(minOf(a,v,z)>15 && maxOf(a,v,z)<249){r+=a;g+=v;blue+=z}
        }
        if(sample!=null)measure(sample) else for(y in 0 until b.height step 9)for(x in 0 until b.width step 9)measure(b.getPixel(x,y))
        if(g<=0){message("请避开纯黑和过曝区域，选择中性灰");return}
        val t=((blue-r)/(r+blue)/.19*100).roundToInt().coerceIn(-100,100)
        val tint=((g-(r+blue)/2)/(.12*g+.065*(r+blue)/2)*100).roundToInt().coerceIn(-100,100)
        commit(modified(activeGrade.set(6,t).set(7,tint).set(79,0).set(80,0)))
        message(if(sample==null)"已按画面平均色自动平衡" else "已按原图灰点平衡")
    }
    private fun pointer(name:String){
        loupe=null;scope.lens=null;mode=if(mode==name)"" else name
        refresh()
    }
    private fun curveValues(x0:Int?=null){
        val line=activeGrade.curves[channel]
        val x=x0 ?: line.getOrNull(1)?.takeIf{line.size>2}?.x ?: 128
        sheet("曲线控制点"){dialog->
            val r=row()
            val inBox=EditText(this@StudioActivity);val outBox=EditText(this@StudioActivity)
            fun number(title:String,box:EditText,v:Int){
                r.put(label(title,13,tones.muted),44,40)
                box.inputType=android.text.InputType.TYPE_CLASS_NUMBER
                box.setText(v.toString());box.setTextColor(tones.text);box.setSelectAllOnFocus(true)
                r.put(box,0,46,1f)
            }
            number("输入",inBox,x);number("输出",outBox,(line.table()[x]*255).roundToInt())
            put(r,FILL,50)
            paragraph("输入与输出范围均为 0–255。同一输入值会更新原有点。")
            val keys=row()
            for(k in line)keys.put(keys.option(k.x.toString()+"→"+k.y,false){
                inBox.setText(k.x.toString());outBox.setText(k.y.toString())
            }.apply{pad(9)},WRAP,34)
            put(strip(keys),FILL,38)
            cta("应用"){
                val a=inBox.text.toString().toIntOrNull();val b=outBox.text.toString().toIntOrNull()
                if(a==null || b==null || a !in 0..255 || b !in 0..255){message("请输入 0 到 255");return@cta}
                dialog.dismiss()
                val curve=(line.filterNot{it.x==a}+Knot(a,b)).sortedBy{it.x}
                commit(modified(activeGrade.copy(curves=activeGrade.curves.replacing(channel,curve))))
            }
        }
    }
    // Compare from a snapshot. The project, original-photo comparison and undo
    // history never see this edit, and lifting the finger restores the cached frame.
    private fun beginComparison(owner:View,alternate:Edit){
        if(!hasPhoto || atHome || busyMessage.isNotEmpty() || alternate==edit || prior!=null)return
        endComparison()
        val resume=requested || drawing || mainThread.hasCallbacks(refine) || picture.after==null
        temporary=Comparison(owner,alternate,scope.graph,scope.lens,resume)
        owner.isPressed=true
        if(owner is ImageView){
            owner.setImageResource(R.drawable.ic_eye_off)
            owner.setColorFilter(tones.accent)
        }
        // Switching detail resolution while comparing would also change grain and sharpening.
        mainThread.removeCallbacks(refine)
        requested=true
        requestFull=true
        dispatchPreview()
    }
    private fun endComparison(owner:View?=null,resume:Boolean=true){
        val old=temporary ?: return
        if(owner!=null && owner!==old.owner)return
        temporary=null
        old.owner.isPressed=false
        if(old.owner is ImageView){
            old.owner.setImageResource(R.drawable.ic_eye)
            old.owner.setColorFilter(tones.text)
        }
        picture.parameterPreview=null
        scope.graph=old.graph
        levelsCard?.current=old.graph
        scope.lens=old.lens
        scope.invalidate()
        requested=false
        if(resume && old.resumePreview && hasPhoto && !atHome && !isFinishing && !isDestroyed){
            requestFull=true
            requested=true
            dispatchPreview()
        }
    }
    private fun previewOnly(view:View,alternate:()->Edit){
        view.setOnLongClickListener{
            beginComparison(view,alternate())
            true
        }
        view.setOnTouchListener{_,event->
            when(event.actionMasked){
                MotionEvent.ACTION_UP,MotionEvent.ACTION_CANCEL,MotionEvent.ACTION_OUTSIDE->endComparison(view)
                MotionEvent.ACTION_MOVE->if(event.x<0 || event.y<0 || event.x>=view.width || event.y>=view.height)
                    endComparison(view)
            }
            false
        }
    }
    private fun profileDialog(){
        sheet("本地显影"){dlg->
            paragraph("RAW 沿用相机白平衡，普通照片从当前色彩起调。5500K 对应原片白平衡，其他色温为相对估算。高光恢复受原始数据限制。自定义配置支持三色校准。")
            listOf("原始","标准","中性","人像","风景","自定义").forEachIndexed{i,s->
                put(option(s,activeGrade.levels[77]==i){dlg.dismiss();commit(modified(activeGrade.set(77,i)))},FILL,40)
            }
        }
    }
    private fun openTools(page:ToolPage,key:Int?=null){
        if(tab==2){
            if(page!=portraitNav.page || key!=null)resetPointer()
            portraitNav.select(page)
            parameter=key ?: lastParameters[page] ?: -1
            if(key==FACE_SKIN && !available(key) && available(BODY_SKIN))parameter=BODY_SKIN
            else if(key!=null && !available(key))message(toolName(key)+"需要清晰的对应部位")
            refresh()
            if(key in 71..76)calibrate()
            return
        }
        if(page!=toolPage || key!=null){
            mode=""
            section=page
            parameter=lastParameters[page] ?: -1
        }
        if(key!=null){
            if(available(key))parameter=key
            else message(toolName(key)+"需要清晰的对应部位")
        }
        refresh()
        if(key in 112..114 && activeGrade.levels[77]!=5)profileDialog()
    }
    private fun LinearLayout.separator(){
        space(4)
        put(View(this@StudioActivity).apply{setBackgroundColor(tones.divider)},1,15)
        space(4)
    }
    private fun toolHeader(){
        val page=toolPage
        val current=ToolGroup.of(page)
        lastTools[current]=page
        val grade=activeGrade
        val groups=if(tab==3)ToolGroup.mask else ToolGroup.grade
        val changed=groups.flatMap{it.pages}.filterTo(mutableSetOf()){item->
            when{
                item==CURVE->grade.curves.any{it!=diagonal}
                else->item.levels.any{grade.levels[it]!=0}
            }
        }
        fun preview(cell:View,pages:List<ToolPage>){
            previewOnly(cell){
                val alternate=if(CURVE in pages)grade.copy(curves=List(5){diagonal})
                    else pages.flatMap{it.levels}.fold(grade){g,key->g.set(key,0)}
                modified(alternate)
            }
        }
        val top=row().apply{pad(5)}
        val toolbar=row()
        val sc=strip(toolbar)
        for(group in groups){
            val active=group==current
            val caption=group.label+if(group.pages.any{it in changed})" ·" else ""
            val button=toolbar.option(caption,active){
                openTools(lastTools[group] ?: group.pages.first())
            }.apply{pad(10);isSelected=active}
            toolbar.put(button,WRAP,31)
            if(active)sc.restoreRow("toolbar/$tab",button)
            preview(button,group.pages)
        }
        top.put(sc,0,FILL,1f)
        top.separator()
        val directory=if(tab==3)"查找蒙版调色工具" else "查找调色工具"
        top.put(icon(R.drawable.ic_search,directory,tones.text,18,34).apply{
            setOnClickListener{
                val catalog=if(tab==3)ToolPage.mask else ToolPage.grade
                sheet(directory){dlg->toolDirectory(dlg,catalog,page,changed,::toolName,::openTools)}
            }
        },34,34)
        controls.put(top,FILL,34)
        if(current.pages.size==1)return

        val sub=row().apply{pad(7)}
        val options=strip(sub).apply{isFillViewport=true}
        fun choice(title:String,active:Boolean,action:()->Unit):TextView{
            val button=sub.option(title,active,action).apply{pad(9);isSelected=active}
            sub.put(button,WRAP,30,1f)
            return button
        }
        for(item in current.pages){
            val caption=item.label+if(item in changed)" ·" else ""
            val button=choice(caption,item==page){openTools(item)}
            if(item==page)options.restoreRow("sub/"+current.label,button)
            preview(button,listOf(item))
        }
        controls.put(options,FILL,31)
    }
    private fun gradePanel(){
        if(layer>=0 && section.family==ToolFamily.CORRECTION){
            section=LIGHT
            parameter=lastParameters[section] ?: 1
        }
        toolHeader()
        when(section){
            HSL->{
                val r=row().apply{pad(10)}
                hslColors.forEachIndexed{i,tint->
                    val ring=FrameLayout(this).apply{
                        contentDescription=hslNames[i]
                        addView(View(this@StudioActivity).apply{background=round(tint,15)},FrameLayout.LayoutParams(dp(21),dp(21),Gravity.CENTER))
                        if(i==band)addView(View(this@StudioActivity).apply{background=round(0,16,tones.text)},FrameLayout.LayoutParams(dp(29),dp(29),Gravity.CENTER))
                        setOnClickListener{band=i;refresh()}
                    }
                    r.put(ring,0,FILL,1f)
                }
                r.put(r.option("取色",mode=="八色"){pointer("八色")},48,31)
                controls.put(r,FILL,32)
                gradeSlider(32+band*3,"色相");gradeSlider(33+band*3,"饱和度");gradeSlider(34+band*3,"明度")
            }
            TONING->{
                choices(listOf("阴影","中间灰","高光","混合"),zone,31){zone=it;refresh()}
                if(zone==3){gradeSlider(96);gradeSlider(97)}
                else{
                    val base=23+zone*3;val l=activeGrade.levels
                    val body=row().apply{pad(6)}
                    val sliders=col()
                    val wheel=ColorWheel(this,l[base],l[base+1]){h,s,end->
                        change(modified(activeGrade.set(base,h).set(base+1,s)),end)
                    }
                    body.put(wheel,if(resources.configuration.screenWidthDp<360)70 else 84,FILL)
                    body.put(sliders,0,FILL,1f)
                    controls.put(body,FILL,0,1f)
                    val stack=controls
                    controls=sliders
                    gradeSlider(base,"色相",false,true);gradeSlider(base+1,"饱和度",false);gradeSlider(base+2,"明度")
                    controls=stack
                }
            }
            CURVE->{
                val tint=listOf(tones.text,hslColors[0],hslColors[3],hslColors[5],tones.accent)[channel]
                val r=row().apply{pad(8)}
                for((i,title) in listOf("RGB","红","绿","蓝","亮度").withIndex())r.put(r.option(title,i==channel){channel=i;refresh()},0,30,1f)
                r.put(r.option("取点",mode=="落点"){pointer("落点")},43,30)
                r.put(r.option("数值",false){curveValues()},43,30)
                val key=channel
                r.singleActions(listOf("RGB","红","绿","蓝","亮度")[key]+"曲线",activeGrade.curves[key]!=diagonal){
                    modified(activeGrade.copy(curves=activeGrade.curves.replacing(key,diagonal)))
                }
                controls.put(r,FILL,33)
                val pad=CurvePad(this,activeGrade.curves[channel],tint){points,end->
                    change(modified(activeGrade.copy(curves=activeGrade.curves.replacing(channel,points))),end)
                }
                pad.distribution=scope.graph ?: picture.after?.let{Distribution(it,false,false)}
                pad.channel=channel
                val graph=row().apply{pad(10,3);put(pad,FILL,FILL)}
                controls.put(graph,FILL,0,1f)
            }
            PICKER->{
                val r=row().apply{pad(12)}
                r.put(r.option("取色",mode=="选色"){pointer("选色")},0,30,1f)
                val show=r.option("按住看范围",false){}
                previewOnly(show){modified(activeGrade.set(111,100))}
                r.put(show,0,30,1.7f)
                r.put(r.option("取色蒙版",mode=="取色蒙版"){pointer("取色蒙版")},0,30,1.5f)
                controls.put(r,FILL,31)
                toolStrip(section.sliders)
            }
            DEVELOP->{
                val profile=listOf("原始","标准","中性","人像","风景","自定义").getOrElse(activeGrade.levels[77]){"原始"}
                val r=row().apply{pad(9)}
                r.put(r.option(profile+" ▾",true){profileDialog()},0,30,1.35f)
                r.put(r.option("原白平衡",false){commit(modified(activeGrade.set(6,0).set(7,0).set(79,0).set(80,0)))},0,30,1.45f)
                r.put(r.option("自动",false){balance(null)},0,30,1f)
                r.put(r.option("灰点",mode=="灰点"){pointer("灰点")},0,30,1f)
                val p3=edit.levels[101]>0
                r.put(r.option(if(p3)"P3" else "sRGB",p3){
                    commit(edit.set(101,if(p3)0 else 100))
                    message(if(p3)"导出 sRGB" else "导出 Display P3，预览为 sRGB")
                },0,30,1f)
                r.levelActions("显影配置",77)
                controls.put(r,FILL,31)
                toolStrip(section.sliders.filter{it !in 112..114 || activeGrade.levels[77]==5})
            }
            LENS->{
                val r=row().apply{pad(8)}
                r.put(r.option("本机镜头配置",false){lensProfiles()},0,29,1f)
                r.put(r.option("重置光学",false){commit(LENS.sliders.fold(edit){e,i->e.set(i,0)})},0,29,1f)
                controls.put(r,FILL,31)
                toolStrip(section.sliders)
            }
            else->toolStrip(section.sliders)
        }
    }
    private fun lensProfiles(){
        val key=pipeline.lensKey()
        sheet("本机镜头配置"){dlg->
            if(key==null){
                paragraph("照片缺少相机或镜头信息。请手动调整，参数会保存在本项目中。")
                return@sheet
            }
            val saved=prefs.getString(key,null)
            val automatic=prefs.getBoolean("auto"+key,false)
            paragraph(key.removePrefix("optics/")+"\n已处理过的 JPG 可能自带畸变和失光校正。自动应用仅用于新导入且信息完全匹配的 RAW。")
            val ids=LENS.sliders
            cta("保存当前五项参数"){
                prefs.edit().putString(key,ids.joinToString(","){edit.levels[it].toString()}).apply()
                dlg.dismiss();lensProfiles()
            }
            if(saved!=null){
                cta("应用已保存的配置"){dlg.dismiss();commit(pipeline.withLens(edit,prefs,false))}
                cta(if(automatic)"关闭 RAW 自动应用" else "开启 RAW 自动应用"){
                    prefs.edit().putBoolean("auto"+key,!automatic).apply();dlg.dismiss()
                }
            }
        }
    }
    private fun framePanel(){
        val g=edit.geometry
        val r=row().apply{pad(12)}
        fun update(g2:Geometry){picture.reset();commit(edit.copy(geometry=g2))}
        fun action(icon:Int,title:String,active:Boolean=false,onClick:()->Unit){
            r.put(icon(icon,title,if(active)tones.accent else tones.text,18,34).apply{setOnClickListener{onClick()}},34,34)
        }
        action(R.drawable.ic_rotate_ccw,"向左旋转"){update(g.copy(turns=(g.turns+3)%4))}
        action(R.drawable.ic_rotate_cw,"向右旋转"){update(g.copy(turns=(g.turns+1)%4))}
        action(R.drawable.ic_flip_horizontal_2,"水平翻转",g.mirror){update(g.copy(mirror=!g.mirror))}
        action(R.drawable.ic_grid_3x3,"三分线不透明度",picture.gridOpacity>0){
            sheet("三分线不透明度"){dialog->
                val amount=label(picture.gridOpacity.toString()+"%",14,tones.accent)
                put(amount,FILL,28)
                put(Dial(this@StudioActivity).apply{
                    value=picture.gridOpacity
                    change={v,end->
                        picture.gridOpacity=v;amount.text=v.toString()+"%"
                        if(end)prefs.edit().putInt("gridOpacity",v).apply()
                    }
                },FILL,44)
                paragraph("调至 0 可隐藏三分线。仅构图时显示，不会导出。")
                cta("完成"){dialog.dismiss()}
            }
        }
        r.space(weight=1f)
        r.put(r.option(if(g.edge>0)"长边 "+g.edge else "输出尺寸",g.edge>0){
            sheet("输出尺寸"){dlg->
                paragraph("当前输出 "+outSize+" 像素。按裁剪比例缩小，保留原图的最大可用尺寸时不会放大。")
                for(n in listOf(0,4096,3000,2048,1600,1080,720)){
                    put(option(if(n==0)"最大可用尺寸" else "长边 "+n+" px",g.edge==n){
                        dlg.dismiss();update(g.copy(edge=n))
                    },FILL,42)
                }
                cta("自定义像素"){dlg.dismiss();input("自定义长边","",true){v->
                    val edge=v.toIntOrNull()
                    if(edge!=null && edge in 64..65535)update(g.copy(edge=edge)) else message("请输入 64 至 65535 之间的数字")
                }}
            }
        },90,34)
        r.put(r.option("重置",false){update(Geometry())},54,34)
        controls.put(r,FILL,37)
        scrollOptions(ratios,g.ratio,31,actions={
            singleActions("裁剪比例",g.ratio!=0){edit.copy(geometry=edit.geometry.copy(ratio=0))}
        }){update(g.copy(ratio=it))}
        val tools=listOf("拉直","垂直矫正","水平矫正","缩放","水平移位","垂直移位")
        scrollOptions(tools,transformTool,31){transformTool=it;refresh()}
        val v=listOf(g.angle,g.vertical,g.horizontal,g.zoom,g.x,g.y)[transformTool]
        slider(tools[transformTool],v,transformTool!=3,display={a->
            when(transformTool){
                0->String.format(Locale.US,"%.1f°",a*.45)
                3->(100+a*2.5).toInt().toString()+"%"
                else->a.toString()
            }
        }){a->
            edit.copy(geometry=when(transformTool){
                0->g.copy(angle=a)
                1->g.copy(vertical=a)
                2->g.copy(horizontal=a)
                3->g.copy(zoom=a)
                4->g.copy(x=a)
                else->g.copy(y=a)
            })
        }
        controls.put(label(if(transformTool>=4)"先缩放或裁剪，再拖动照片调整位置" else "拖动照片取景   ·   自动裁去旋转和矫正产生的空白",11,tones.muted),FILL,18)
    }
    private fun calibrate(){
        val p=target()
        if(p==null || !p.supports(56)){message("未定位到清晰睁开的眼睛");return}
        val raw=original ?: return
        val visible=(0..1).filter{p.eyeVisible(it)}
        val areas=visible.associateWith{EyeRegion(p,it,raw.width,raw.height)}
        waiting("正在放大眼部")
        worker.execute {
            try{
                val eyes=areas.mapValues{pipeline.detail(it.value.rect)}
                ui{
                    waiting()
                    val offsets=List(2){k->IntArray(3){i->activeGrade.levels[71+3*k+i]}}
                    sheet("校准双眼"){dialog->
                        paragraph("点按或拖动十字对准瞳孔，调整圆环贴合虹膜。亮眼、美瞳和反光使用此定位。")
                        for(k in visible){
                            val eye=EyeAlignment(this@StudioActivity,eyes.getValue(k),areas.getValue(k),offsets[k])
                            val side=if(k==0)"原图左侧" else "原图右侧"
                            val header=row()
                            val line=row()
                            val axes=listOf("横移","纵移","虹膜大小")
                            fun selectAxis(axis:Int){
                                header.removeAllViews()
                                line.removeAllViews()
                                eye.bypass=-1
                                header.put(label(side,13,tones.text,true),0,FILL,1.2f)
                                axes.forEachIndexed{i,name->
                                    header.put(header.option(name,i==axis){selectAxis(i)},0,FILL,if(i==2)1.3f else .8f)
                                }
                                header.put(header.option("整眼复位",false){
                                    offsets[k].fill(0)
                                    selectAxis(axis)
                                },0,FILL,1.3f)
                                val dial=Dial(this@StudioActivity).apply{
                                    signed=true
                                    contentDescription=side+axes[axis]
                                }
                                val amount=label("",13,tones.accent,true)
                                line.put(dial,0,FILL,1f)
                                line.put(amount,42,FILL)
                                val actions=ParameterActions(line,side+axes[axis],true,
                                    {button->eye.bypass=axis;button.isPressed=true},
                                    {eye.bypass=-1},
                                    {offsets[k][axis]=0;eye.onPositionChange();eye.invalidate()})
                                eye.onPositionChange={
                                    val value=offsets[k][axis]
                                    dial.value=value
                                    amount.text=value.toString()
                                    actions.enable(value!=0,value!=0)
                                }
                                dial.change={v,_->
                                    eye.bypass=-1
                                    offsets[k][axis]=v
                                    eye.onPositionChange()
                                }
                                eye.onPositionChange()
                            }
                            selectAxis(2)
                            put(header,FILL,34)
                            put(line,FILL,37)
                            put(eye,FILL,140)
                        }
                        space(h=10)
                        cta("应用校准"){
                            var next=activeGrade
                            for(i in 0..5)next=next.set(71+i,offsets[i/3][i%3])
                            dialog.dismiss()
                            commit(modified(next))
                        }
                    }
                }
            }catch(t:Throwable){ui{waiting();notice("校准失败",t.message.orEmpty())}}
        }
    }
    private var who=0
    private fun switchPerson(index:Int){
        if(index !in subjects().indices || who==index)return
        resetPointer()
        who=index
        refresh()
    }
    private var clone:Dot?=null
    private var radius=16
    private var pressure=60
    private var softness=79
    private var brushKey=0
    private fun subjects()=edit.people.ifEmpty{portrait?.all()?.map{Subject(it.points.toList())}.orEmpty()}
    private fun target():Portrait?=if(edit.people.isNotEmpty())edit.people.getOrNull(who)?.portrait() else portrait?.all()?.getOrNull(who)
    private fun modified(g:Grade):Edit{
        if(tab!=2)return edit.update(layer,g)
        val all=subjects()
        if(all.isEmpty() || who !in all.indices)return edit
        return if(who==0)edit.copy(global=g,people=all)
            else edit.copy(people=all.replacing(who,all[who].copy(levels=g.levels)))
    }
    private fun moveJoint(i:Int,p:Dot):Edit{
        val all=subjects();val old=all[who]
        val positions=old.points.toMutableList()
        positions[i*2]=p.x;positions[i*2+1]=p.y
        return edit.copy(people=all.replacing(who,old.copy(points=positions)))
    }
    private fun sourceAt(p:Dot):Dot{
        val q=pipeline.transform(edit).sourcePoint(p.x,p.y)
        if(edit.levels[98]==0)return q
        val dx=q.x-.5f;val dy=q.y-.5f
        val w=pipeline.width.toFloat();val h=pipeline.height.toFloat()
        val k=.002f*edit.levels[98]
        val ratio=(1+4*k*(w*w*dx*dx+h*h*dy*dy)/(w*w+h*h))/(1+maxOf(0f,k))
        return Dot(.5f+dx*ratio,.5f+dy*ratio)
    }
    private fun screenAt(q:Dot):Dot{
        val m=pipeline.transform(edit)
        if(edit.levels[98]==0)return m.screenPoint(q)
        val w=pipeline.width.toFloat();val h=pipeline.height.toFloat()
        val dx=q.x-.5f;val dy=q.y-.5f;val k=.002f*edit.levels[98]
        val r=4*k*(w*w*dx*dx+h*h*dy*dy)/(w*w+h*h)
        var scale=1f
        repeat(5){
            val r2=r*scale*scale
            scale-=((1+r2)*scale-1-maxOf(0f,k))/(1+3*r2).coerceAtLeast(.1f)
            scale=scale.coerceIn(.5f,1.3f)
        }
        return m.screenPoint(Dot(.5f+dx*scale,.5f+dy*scale))
    }
    private val jointLines=listOf(6 to 7,6 to 52,7 to 53,52 to 54,53 to 55,6 to 8,7 to 9,8 to 9,8 to 56,9 to 57,56 to 58,57 to 59)
    private fun Scope.bindRetouch(){
        val t=target()
        val l=activeGrade.levels
        val people=subjects()
        val beauty=portraitNav.page
        if(beauty?.family==ToolFamily.MANUAL && mode!="移动"){
            val kind=beauty.brushKinds.first+subtool
            tool=true
            guide=when(kind){
                0->"沿需要移动的方向轻推"
                1,2->"点按需要调整的部位"
                3->"涂抹还原局部液化"
                4->"涂抹锁定背景与轮廓"
                5->"涂抹解除锁定"
                6->"轻点瑕疵，周围像素自动融合"
                else->if(clone==null)"先点取样源" else "轻点需要覆盖的位置"
            }
            brushRadius=(.004f+.00135f*radius)
            val size=pipeline.strokeWidth(edit,brushRadius)
            if(kind in 4..5)lockMarks=edit.brushes.filter{it.kind in 4..5}.map{
                Triple(screenAt(it.start),screenAt(it.end),(if(it.kind==4)2f else -2f)*it.radius/pipeline.strokeWidth(edit,1f))
            }
            if(kind==7)clone?.let{points=mapOf(0 to screenAt(it))}
            var from:Dot?=null
            hit={p,a,_->
                val q=sourceAt(p)
                if(a==MotionEvent.ACTION_DOWN)from=q
                val end=a==MotionEvent.ACTION_UP || a==MotionEvent.ACTION_CANCEL
                val f=from ?: q
                val lock=kind==4 || kind==5
                val moved=hypot((q.x-f.x)*pipeline.width,(q.y-f.y)*pipeline.height)
                val step=max(1f,size*min(pipeline.width,pipeline.height)*.36f)
                if(kind==7 && clone==null){
                    if(end){clone=q;refresh()}
                }else if(end || (kind==0 || kind in 3..5) && moved>step){
                    val value=if(lock)1f else pressure/100f
                    val point=when(kind){0,4,5->f;else->q}
                    val dest=if(kind==7)clone ?: q else q
                    val b=Retouch(kind,point,dest,size,value,softness/100f)
                    val next=if(kind==0 && moved<1f || edit.brushes.size>=20000)edit else edit.copy(brushes=edit.brushes+b)
                    if(lock)lockMarks=lockMarks+Triple(screenAt(f),p,(if(kind==4)2 else -2)*brushRadius)
                    change(next,end)
                    from=q
                }
            }
            return
        }
        if(t==null)return
        fun known(i:Int)=t.point(i).let{it.x>0 || it.y>0}
        fun joints()=jointLines.flatMap{listOf(it.first,it.second)}.distinct().filter{known(it)}.associateWith{screenAt(t.point(it))}
        if(beauty?.family==ToolFamily.BODY && mode=="关节"){
            tool=true
            guide="拖动关节校准  ·  点手臂或腿切换侧别"
            points=joints();lines=jointLines
            var moved=false
            hit={p,a,i->
                if(a==MotionEvent.ACTION_DOWN)moved=false
                val finish=a==MotionEvent.ACTION_UP || a==MotionEvent.ACTION_CANCEL
                if(i>=0 && (a==MotionEvent.ACTION_MOVE || moved)){
                    moved=true
                    change(moveJoint(i,sourceAt(p)),finish)
                    points=points+(i to p)
                }else if(finish){
                    val j=if(i>=0)i else points.minByOrNull{hypot(it.value.x-p.x,it.value.y-p.y)}?.key
                    if(j!=null){
                        val side=if(j in listOf(6,7,52,53,54,55))6 else 8
                        val right=(t.point(side).x<t.point(side+1).x)==(j%2==1)
                        val key=(if(side==6)227 else if(j>=58)231 else 229)+if(right)1 else 0
                        if(available(key))openTools(if(side==6)ARMS else LEGS,key)
                    }
                }
            }
        }else if(beauty==HEIGHT && mode=="增高"){
            tool=true;showHeight=true
            guide="拖两条线限定原片增高范围"
            fun boundary(key:Int,point:Int,default:Float)=if(l[key]>0)l[key]/100f else if(known(point))t.point(point).y else default
            val top=boundary(234,8,.46f);val bottom=boundary(235,58,.93f)
            points=mapOf(234 to screenAt(Dot(.5f,top)),235 to screenAt(Dot(.5f,bottom)))
            hit={p,a,i->
                if(i>=0){
                    val y=sourceAt(p).y
                    val v=(100*y).roundToInt().coerceIn(if(i==234)1 else (top*100).toInt().coerceAtMost(96)+3,if(i==235)100 else (bottom*100).toInt().coerceAtLeast(4)-3)
                    points=points+(i to screenAt(Dot(.5f,v*.01f)))
                    change(modified(activeGrade.set(i,v)),a==MotionEvent.ACTION_UP || a==MotionEvent.ACTION_CANCEL)
                }
            }
        }else if(beauty?.family==ToolFamily.LIGHTING && mode=="光源" && t.face){
            tool=true;guide="拖动光源  ·  方向相对所选面部"
            val anchor=t.point(60).takeIf{known(60)} ?: t.point(0)
            val dx=max(.06f,abs(t.point(2).x-t.point(3).x)*1.2f)
            val dy=dx*pipeline.width/pipeline.height
            points=mapOf(0 to screenAt(Dot(anchor.x+dx*l[186]*.01f,anchor.y+dy*l[187]*.01f)))
            hit={p,a,_->
                val q=sourceAt(p)
                val x=((q.x-anchor.x)/dx*100).roundToInt().coerceIn(-100,100)
                val y=((q.y-anchor.y)/dy*100).roundToInt().coerceIn(-100,100)
                points=mapOf(0 to p)
                change(modified(activeGrade.set(186,x).set(187,y).set(185,l[185].takeIf{it!=0} ?: 45)),a==MotionEvent.ACTION_UP || a==MotionEvent.ACTION_CANCEL)
            }
        }else if(people.size>1){
            tool=true;selectOnly=true;activePerson=who
            points=people.indices.associateWith{
                val face=people[it].portrait()
                val a=if(face.face)0 else 6
                val u=face.point(a);val v=face.point(a+1)
                val centerY=(u.y+v.y)/2
                val forehead=face.point(111)
                val top=if(face.face && forehead.y>0f)minOf(forehead.y,centerY)-.065f else centerY-.048f
                screenAt(Dot((u.x+v.x)/2,top.coerceIn(.04f,.96f)))
            }
            hit={_,a,i->if(i>=0 && a==MotionEvent.ACTION_UP)switchPerson(i)}
        }
    }
    private fun paintPanel(beauty:ToolPage){
        val spot=beauty==SPOT
        val names=when(beauty){
            SPOT->listOf("融合","仿制","重新取样","移动")
            PROTECT->listOf("保护","解锁","移动")
            else->listOf("推拉","放大","收缩","还原","移动")
        }
        choices(names,if(mode=="移动")names.lastIndex else subtool,34){i->
            if(i==names.lastIndex)mode=if(mode=="移动")"" else "移动"
            else{
                mode=""
                if(spot && i==2){clone=null;subtool=1}else subtool=i
                if(subtool!=1)clone=null
            }
            refresh()
        }
        if(beauty==PROTECT){
            brushKey=0
            controls.put(label("笔径  ·  锁定的区域不随液化和身形调整移动",12,tones.muted),FILL,32)
        }else choices(listOf("笔径","力度","边缘柔和"),brushKey,32){brushKey=it;refresh()}
        val r=row().apply{pad(18)}
        val v=listOf(radius,pressure,softness)[brushKey]
        val text=label(v.toString(),13,tones.accent,true)
        r.put(Dial(this).apply{
            value=v
            change={n,end->
                when(brushKey){0->radius=n;1->pressure=n;else->softness=n}
                text.text=n.toString()
                if(end)bindScope()
            }
        },0,FILL,1f)
        r.put(text,44,FILL);controls.put(r,FILL,0,1f)
    }
    private fun backPortrait(){
        if(portraitNav.back()){
            resetPointer()
            parameter=-1
            refresh()
        }
    }
    private fun enterPortrait(group:ToolGroup){
        resetPointer()
        portraitNav.enter(group)
        parameter=portraitNav.page?.let{lastParameters[it]} ?: -1
        refresh()
    }
    private fun portraitPanel(){
        val p=target()
        val page=portraitNav.page
        val grade=activeGrade
        val changed=ToolPage.portrait.values.flatten().filterTo(mutableSetOf()){item->
            if(item.family==ToolFamily.MANUAL)edit.brushes.any{it.kind in item.brushKinds}
            else item.levels.any{grade.levels[it]!=defaults[it]}
        }
        val status=when{
            p!=null->null
            portrait==null->"正在本机识别人像…"
            else->"未识别到人物，可用手动精修"
        }
        fun search(){
            sheet("查找人像工具"){dialog->
                toolDirectory(dialog,ToolPage.portrait,page,changed,::toolName,::openTools)
            }
        }
        PortraitMenu(controls,portraitNav,changed,grade,::toolName,::backPortrait,::search,
            ::enterPortrait,::openTools){row,key,cell->row.restoreRow(key,cell)}.render(status)
        if(page==null)return
        if(page.family==ToolFamily.MANUAL){paintPanel(page);return}
        if(p==null || !p.face && page.family!=ToolFamily.BODY && page.family!=ToolFamily.SKIN){
            controls.put(label(status ?: "未识别到清晰面部，可用手动精修",13,tones.muted),FILL,0,1f)
            return
        }
        val levels=grade.levels
        when(page){
            GLINT,IRIS->{eyeStylePanel(page,p);return}
            SMOOTH->scrollOptions(portraitChoices.getValue(127),levels[127],30,
                actions={levelActions("磨皮模式",127)}){i->
                val skin=if(parameter==BODY_SKIN || !p.face)BODY_SKIN else FACE_SKIN
                val next=grade.set(127,i)
                if(levels[FACE_SKIN]==0 && levels[BODY_SKIN]==0){
                    parameter=skin
                    lastParameters[SMOOTH]=skin
                    commit(modified(next.set(skin,50)))
                }else commit(modified(next))
            }
            RELIGHT->{
                scrollOptions(portraitChoices.getValue(184),levels[184],40,
                    actions={levelActions("光型",184)}){i->
                    commit(modified(grade.set(184,i).set(185,levels[185].takeIf{it!=0} ?: 45)))
                }
                gradeSlider(185)
                return
            }
            else->Unit
        }
        val keys=when(page.family){
            ToolFamily.BODY->{
                bodyOptions(page,grade)
                if(parameter==238)listOf(238)+page.sliders else page.sliders
            }
            ToolFamily.EYES->{
                val eyes=row().apply{pad(8)}
                eyes.put(eyes.option("校准双眼"+if((71..76).any{levels[it]!=0})" ·" else "",false){calibrate()},84,FILL)
                eyes.put(label(if(p.refined)"已精细定位" else "可手动校正瞳孔位置",12,tones.muted),0,FILL,1f)
                controls.put(eyes,FILL,30)
                page.sliders
            }
            ToolFamily.LIGHTING->{
                val light=row().apply{pad(7)}
                light.put(light.option("拖动光源",mode=="光源"){pointer("光源")},90,FILL)
                if(levels[185]==0)light.put(light.option("开启补光",false){commit(modified(grade.set(185,45)))},90,FILL)
                controls.put(light,FILL,30)
                page.sliders
            }
            else->page.sliders
        }
        if(keys.any{available(it)})toolStrip(keys)
        else controls.put(label(if(page.family==ToolFamily.EYES)"未定位到清晰睁开的眼睛" else "未定位到对应部位，可使用手动液化",13,tones.muted),FILL,0,1f)
    }
    private fun bodyOptions(page:ToolPage,grade:Grade){
        val tools=row().apply{pad(6)}
        val strip=strip(tools)
        fun button(title:String,selected:Boolean,click:()->Unit){
            val item=tools.option(title,selected,click).apply{pad(8)}
            tools.put(item,WRAP,FILL)
            if(selected && title!="背景保护")strip.restoreRow("body/options/"+page,item)
        }
        if(page==HEIGHT)button("增高范围",mode=="增高"){pointer("增高")}
        button("关节",mode=="关节"){pointer("关节")}
        button("影响宽度"+if(grade.levels[238]!=0)" ·" else "",parameter==238){openTools(page,238)}
        button("背景保护",grade.levels[233]==0){
            commit(modified(grade.set(233,1-grade.levels[233])))
        }
        tools.levelActions("背景保护",233)
        controls.put(strip,FILL,30)
    }
    private fun eyeStylePanel(beauty:ToolPage,p:Portrait){
        val glint=beauty==GLINT
        val index=if(glint)56 else 58
        val r0=row().apply{pad(8)}
        val details=glint && parameter in beauty.sliders
        if(glint){
            val title=if(details)"选择样式" else "反光细节"+if(beauty.sliders.any{activeGrade.levels[it]!=0})" ·" else ""
            r0.put(r0.option(title,details){
                openTools(GLINT,if(details)57 else lastParameters[GLINT]?.takeIf{it in GLINT.sliders} ?: 178)
            },0,FILL,1f)
        }else{
            r0.put(label(if(p.supports(56))"选择美瞳颜色" else "未定位到睁开的眼睛",12,tones.muted).fitControl(10),0,FILL,1f)
        }
        r0.put(r0.option("校准双眼",false){calibrate()},85,31)
        r0.levelActions(if(glint)"眼神光样式" else "美瞳样式",index)
        controls.put(r0,FILL,31)
        if(details){
            if(available(178))toolStrip(beauty.sliders)
            else controls.put(label("未定位到清晰睁开的眼睛",13,tones.muted),FILL,0,1f)
            return
        }
        lastParameters[beauty]=index+1
        val names=portraitChoices.getValue(index)
        val shades=listOf(tones.raised,0xffbd884c.toInt(),0xff83a8c3.toInt(),0xff72926a.toInt(),0xff998aa8.toInt(),0xff78513c.toInt())
        val enabled=available(index)
        val r=row().apply{pad(9);if(!enabled)alpha=.35f}
        for((k,title) in names.withIndex()){
            val selected=k==activeGrade.levels[index]
            val tint=if(selected)tones.accent else tones.text
            val cell=col().apply{
                gravity=Gravity.CENTER
                val glyph=if(glint) listOf("∅","••","⊞","○","✦")[k] else if(k==0)"∅" else "●"
                put(label(glyph,21,if(glint || k==0)tint else 0xa0181411.toInt()).apply{
                    background=round(if(glint)tones.raised else shades[k],18,if(selected)tones.accent else 0)
                },31,31)
                space(h=2);put(label(title,11,tint))
                background=tap()
                setOnClickListener{
                    if(enabled)commit(modified(activeGrade.set(index,k).set(index+1,if(k==0)0 else activeGrade.levels[index+1].takeIf{it>0} ?: if(glint)65 else 48)))
                    else message("需要清晰且睁开的眼睛")
                }
            }
            r.put(cell,0,FILL,1f)
        }
        controls.put(r,FILL,53)
        slider(if(glint)"反光强度" else "美瞳强度",activeGrade.levels[index+1],false,enabled=enabled && activeGrade.levels[index]>0){
            modified(activeGrade.set(index+1,it))
        }
    }
    @Suppress("DEPRECATION")
    private fun input(title:String,initial:String,numeric:Boolean=false,summary:String?=null,done:(String)->Unit){
        var field:EditText?=null
        sheet(title){dlg->
            summary?.let{paragraph(it)}
            val previous=field
            val text=EditText(this@StudioActivity).apply{
                if(numeric)inputType=android.text.InputType.TYPE_CLASS_NUMBER
                setSingleLine()
                filters=arrayOf(android.text.InputFilter.LengthFilter(40))
                setText(previous?.text ?: initial);setSelectAllOnFocus(previous==null)
                if(previous!=null)setSelection(previous.selectionStart.coerceIn(0,length()),previous.selectionEnd.coerceIn(0,length()))
                setTextColor(tones.text);setHintTextColor(tones.muted)
                hint=if(numeric)"长边像素" else "输入名称"
            }
            field=text
            put(text,FILL,56)
            cta("确定"){
                val name=text.text.toString().trim()
                if(name.isNotEmpty()){dlg.dismiss();done(name)} else message("请填写内容")
            }
            text.requestFocus()
            dlg.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        }
    }
    private fun disk(task:()->Unit){
        if(busyMessage.isNotEmpty())return
        waiting("正在更新本地资料")
        worker.execute{
            try{task();val saved=archive.list(true);ui{presets=saved;waiting();if(atHome)gallery()else refresh()}}
            catch(t:Throwable){ui{waiting();notice("保存失败",t.message ?: "请检查存储空间")}}
        }
    }
    private fun manage(item:Entry){
        val kind=if(item.preset)"预设" else "项目"
        sheet(item.name){dlg->
            if(item.preset && hasPhoto)cta("导出参数图"){dlg.dismiss();exportRecipe(item)}
            cta("重命名"){dlg.dismiss();input("重命名"+kind,item.name){name->
                disk{val next=archive.rename(item,name);ui{if(project?.dir==item.dir)project=next}}
            }}
            put(label("删除"+kind,15,tones.danger).apply{
                setOnClickListener{
                    dlg.dismiss()
                    sheet("删除"+kind){confirm->
                        paragraph("确定删除「"+item.name+"」？"+if(item.preset)"此操作无法撤销。" else "将删除本地原片副本和编辑参数。相册中的照片会保留。")
                        cta("确认删除"){
                            confirm.dismiss();disk{archive.delete(item);ui{if(project?.dir==item.dir)project=null}}
                        }
                    }
                }
            },FILL,52)
        }
    }
    private fun exportRecipe(saved:Entry?=null){
        if(!hasPhoto || busyMessage.isNotEmpty())return
        val person=saved?.portraitPreset ?: portraitPresets
        if(person && !hasPortraitTarget())return
        val snapshot=saved?.edit ?: currentPreset() ?: return
        val groups=presetGroups(snapshot,person)
        if(groups.isEmpty()){message("此预设没有可导出的参数");return}
        if(person && !supportedPreset(snapshot))return
        val title=saved?.name ?: presets.firstOrNull{it.portraitPreset==person && it.edit==snapshot}?.name
            ?: if(person)"当前人像" else "当前调色"
        val pipe=pipeline
        val base=Edit(library.original,geometry=edit.geometry)
        val applied=if(person){
            // Use target landmarks only for rendering. No landmarks travel in the code.
            val detected=subjects()
            val local=if(who==0)edit.levels else detected[who].levels
            val selected=snapshot.levels.mapIndexed { key,v->
                if(key in 71..76 || key in 234..235)local[key] else v
            }
            base.copy(global=if(who==0)Grade(selected) else Grade(),people=detected.mapIndexed { i,t->
                Subject(t.points,if(i==who && i!=0)selected else defaults)
            })
        }else snapshot.copy(geometry=edit.geometry)
        waiting("正在生成参数图")
        worker.execute{
            try{
                // Use the same crop on both sides. Never commit a saved preset
                // to the project merely to preview or share its settings.
                val code=PresetCodec.encode(title,person,snapshot)
                val before=pipe.render(base)
                val after=pipe.render(applied)
                val print=RecipePrint(applicationContext,title,groups,before,after,code,person)
                ui{
                    waiting()
                    if(pipe===pipeline && hasPhoto && !atHome)recipePreview(print)
                }
            }catch(t:Throwable){ui{waiting();notice("生成参数图失败",t.message ?: "请稍后重试")}}
        }
    }
    private fun recipePreview(print:RecipePrint){
        val dialog=Dialog(this)
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)
        val body=col()
        dialog.setContentView(body)
        fun bind(){
            body.removeAllViews()
            body.background=round(tones.panel,20)
            val title=row().apply{pad(14)}
            title.put(label("导出参数图",17,tones.text,true).apply{gravity=Gravity.CENTER_VERTICAL},0,FILL,1f)
            title.put(label("PNG  ·  "+RecipePrint.WIDTH+" × "+print.height,11,tones.muted))
            title.put(icon(R.drawable.ic_x,"关闭",tones.muted,19,38).apply{setOnClickListener{dialog.dismiss()}},38,38)
            body.put(title,FILL,52)
            val preview=ScrollView(this).apply{
                addView(print.preview(this@StudioActivity),ViewGroup.LayoutParams(FILL,WRAP))
            }
            body.put(preview,FILL,0,1f)
            val footer=row().apply{pad(14,8)}
            footer.put(label("分享",16,tones.accent,true).apply{
                background=tap(tones.selected,22)
                setOnClickListener{
                    prepareShare("image/png","分享参数图"){ _->
                        PhotoShare.prepare(applicationContext,"iCyan_Preset","png","image/png"){file->
                            file.outputStream().use{print.writePng(it)}
                        }
                    }
                }
            },0,46,1f)
            footer.space(10)
            footer.put(label("保存到相册",16,tones.base,true).apply{
                background=tap(tones.action,22)
                setOnClickListener{
                    dialog.dismiss()
                    waiting("正在保存参数图")
                    worker.execute{
                        try{
                            print.saveToAlbum(applicationContext)
                            ui{waiting();message("参数图已保存到相册 · iCyanFilm")}
                        }catch(t:Throwable){ui{waiting();notice("保存参数图失败",t.message ?: "请检查剩余空间")}}
                    }
                }
            },0,46,1.6f)
            body.put(label("分享到微信时建议发送原图，以便完整识别预设",12,tones.muted).fitControl(10),FILL,22)
            body.put(footer,FILL,66)
            dialog.window?.apply{
                setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
                tones.applyTo(this,sheet=true)
                val screen=resources.displayMetrics
                val w=minOf(screen.widthPixels-dp(20),dp(520))
                val h=(print.height*w.toDouble()/RecipePrint.WIDTH).roundToInt()+dp(140)
                setLayout(w,minOf(h,(screen.heightPixels*.87f).roundToInt()))
            }
        }
        dialogs[dialog]=::bind
        dialog.setOnDismissListener{dialogs.remove(dialog)}
        bind()
        dialog.show()
    }
    private fun presetGroups(snapshot:Edit,person:Boolean)=
        if(person)portraitGroups(snapshot,::toolName)else recipeGroups(snapshot,::toolName)

    private fun hasPortraitTarget():Boolean {
        if(target()!=null)return true
        message(if(loadingPortrait)"正在本机识别人像" else "未识别到人物，请换一张人像照片")
        return false
    }
    private fun supportedPreset(snapshot:Edit):Boolean {
        val person=target() ?: return false
        if(portraitPresetKeys.any{it!=127 && snapshot.levels[it]!=0 && person.supports(it)})return true
        message("未定位到预设所需部位，请选择其他人物")
        return false
    }
    private fun currentPreset():Edit? {
        val snapshot=if(portraitPresets){
            if(!hasPortraitTarget())return null
            edit.copy(people=subjects()).portraitPreset(library.original,who)
        }else edit.asPreset()
        if(presetGroups(snapshot,portraitPresets).isNotEmpty())return snapshot
        message(if(portraitPresets)"请先调整当前人物的精修参数" else "请先调整颜色、选择胶片或添加蒙版")
        return null
    }
    private fun savePreset(snapshot:Edit,person:Boolean,title:String){
        val type=if(person)"人像预设" else "调色预设"
        val name=if(title.isNotBlank())title else type+" "+(presets.count{it.portraitPreset==person}+1)
        val summary=presetGroups(snapshot,person).joinToString(" · "){it.title}
        input("保存"+type,name,summary=summary){chosen->
            disk{
                archive.preset(chosen,snapshot,person)
                ui{portraitPresets=person;message("已保存到"+type)}
            }
        }
    }
    private fun pickRecipe(){
        try{
            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type="image/*"
                putExtra(Intent.EXTRA_LOCAL_ONLY,true)
            },REQUEST_RECIPE)
        }catch(_:ActivityNotFoundException){message("无法打开系统选片器")}
    }
    private fun recognizeRecipe(uri:Uri){
        val id=sourceNumber
        waiting("正在本机识别参数图")
        worker.execute{
            try{
                val data=PresetCodec.decode(RecipeCode.read(applicationContext,uri),library)
                require(presetGroups(data.edit,data.portrait).isNotEmpty()){"预设中没有可用参数"}
                ui{
                    waiting()
                    if(id==sourceNumber && hasPhoto && !atHome)savePreset(data.edit,data.portrait,data.name)
                }
            }catch(e:Exception){
                val text=(e as? IllegalArgumentException)?.message?.takeIf{it.startsWith("预设") || it.startsWith("参数图") || it.startsWith("未找到预设")}
                ui{waiting();notice("无法识别参数图",text ?: "请选择完整的新版参数图，或请对方发送 PNG 原图。")}
            }
        }
    }
    private fun applySavedPreset(item:Entry){
        if(item.portraitPreset){
            if(!hasPortraitTarget() || !supportedPreset(item.edit))return
            commit(edit.applyPortraitPreset(item.edit,subjects(),who))
            message("已应用到人物 "+(who+1))
            return
        }
        val next=edit.applyPreset(item.edit)
        if(next.masks.isEmpty()){commit(next);message("已应用 "+item.name)}
        else identify{coverage->
            commit(next)
            val missing=next.masks.flatMap{(k,g)->g.region(k).automaticIds}.distinct().filter{coverage[it]==0}.map{maskNames[it]}
            message(if(missing.isEmpty())"已应用并匹配蒙版" else "未匹配选区 · "+missing.joinToString("、"))
        }
    }
    private fun presetPanel(){
        if(portraitPresets && portrait==null && edit.people.isEmpty())detect()
        val status=when{
            !portraitPresets->null
            loadingPortrait->"识别人物中…"
            target()==null->"未识别到人物"
            subjects().size>1->"当前人物 "+(who+1)
            else->null
        }
        controls.presetPanel(portraitPresets,presets,status,
            choose={person->if(person!=portraitPresets){portraitPresets=person;refresh()}},
            recognize=::pickRecipe,export={exportRecipe()},
            save={currentPreset()?.let{savePreset(it,portraitPresets,"")}},
            applyPreset=::applySavedPreset,manage=::manage)
    }
    private fun filmPanel() {
        val last=if(::category.isInitialized) category.scrollX else 0
        controls.removeAllViews()
        val scroll=row()
        items=strip(scroll)
        if(tab==0) {
            val cats=row().apply{pad(9)}
            category=strip(cats)
            library.groups.forEach { name->
                val active=group==name
                val button=col().apply {
                    gravity=Gravity.CENTER
                    background=tap()
                    pad(10)
                    put(label(name,14,if(active)tones.accent else tones.muted,active),WRAP,31)
                    put(View(this@StudioActivity).apply {background=round(if(active)tones.accent else 0,2)},17,2)
                    setOnClickListener {
                        if(group!=name) {group=name;refresh()}
                    }
                }
                cats.put(button,WRAP,FILL)
            }
            category.post{category.scrollTo(last,0)}
            controls.put(category,FILL,34)
            controls.space(h=2)
            scroll.pad(13)
            val choices=library.list(group,stars)
            choices.forEach { f ->
                val active=edit.film.id==f.id
                val card=col().apply {
                    gravity=Gravity.CENTER_HORIZONTAL
                    background=tap()
                    val art=ImageView(this@StudioActivity).apply{
                        background=round(tones.raised,7);clipToOutline=true
                        scaleType=ImageView.ScaleType.CENTER_CROP
                        contentDescription=f.name
                    }
                    thumbnails[f.id]?.let { art.setImageBitmap(it) } ?: thumbnail(f,art)
                    val holder=FrameLayout(this@StudioActivity).apply{
                        val inset=if(active)4 else 2
                        pad(inset,inset)
                        if(active)background=round(0,10,tones.accent)
                        addView(art,FrameLayout.LayoutParams(FILL,FILL))
                        if(f.id==0){
                            val no=icon(R.drawable.ic_circle_slash,"无胶片",Color.WHITE,22,32)
                            no.background=round(0x70000000,16)
                            addView(no,FrameLayout.LayoutParams(dp(32),dp(32),Gravity.CENTER))
                        }
                    }
                    put(holder,FILL,0,1f)
                    put(label(f.label,11,if(active)tones.accent else tones.text,active).apply{
                        isSingleLine=true;ellipsize=TextUtils.TruncateAt.END
                        setAutoSizeTextTypeUniformWithConfiguration(9,11,1,android.util.TypedValue.COMPLEX_UNIT_SP)
                    },FILL,23)
                    setOnClickListener {
                        if(active) details() else commit(edit.copy(film=f))
                    }
                    setOnLongClickListener { if(f.id!=0) favorite(f);true }
                }
                scroll.put(card,63,FILL)
                scroll.space(7)
            }
            if(group=="收藏" && choices.size==1) scroll.put(label("长按胶片缩略图即可收藏",13,tones.muted).apply{pad(15)})
        }
        controls.put(items,FILL,0,1f)
        val saved=edit.film.id.toString() in stars
        val heart=icon(R.drawable.ic_heart,"收藏胶片",if(saved)tones.accent else tones.muted,18,32)
        if(saved)heart.background=round(tones.selected,16)
        heart.setOnClickListener{favorite(edit.film)}
        slider("强度",edit.levels[0],signed=false,zero=defaults[0],enabled=available(0),off=0,trailing=heart){
            edit.set(0,it)
        }
    }
    private fun available(i:Int)=when(i) {
        0->edit.film.id!=0
        in portraitKeys->target()?.supports(i)==true
        else->true
    }
    private fun favorite(film:Film){
        if(film.id==0){message("先选择一款胶片");return}
        val s=stars.toMutableSet()
        val key=film.id.toString()
        val drop=!s.add(key)
        if(drop)s.remove(key)
        prefs.edit().putStringSet("stars",s).apply()
        message(if(drop)"已取消收藏" else "已收藏 "+film.name)
        refreshKeepingPosition()
    }
    private fun refreshKeepingPosition(){
        if(tab!=0 || !::items.isInitialized){refresh();return}
        val pos=items.scrollX
        refresh()
        val strip=items
        strip.post{strip.scrollTo(pos,0)}
    }
    private fun remember(old:Edit) {
        history.addLast(old)
        if(history.size>60)history.removeFirst()
        future.clear()
    }
    private fun commit(next:Edit) {
        if(edit==next)return
        remember(edit);edit=next;changed()
    }
    private fun changed(){ showMask=painting && selection in edit.masks;refreshKeepingPosition();render(false) }
    private fun ui(action:()->Unit)=runOnUiThread { if(!isDestroyed && !isFinishing)action() }
    private fun message(text:String){Toast.makeText(this,text,Toast.LENGTH_SHORT).show()}
    private fun waiting(text:String=""){
        busyMessage=text
        busy.visibility=if(text.isEmpty())View.GONE else View.VISIBLE
        status.text=text
        if(text.isEmpty()) window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }
    private var picker:ImportGrid?=null
    private val imagePermissions get()=when{
        Build.VERSION.SDK_INT>=34->arrayOf(android.Manifest.permission.READ_MEDIA_IMAGES,android.Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        Build.VERSION.SDK_INT>=33->arrayOf(android.Manifest.permission.READ_MEDIA_IMAGES)
        else->arrayOf(android.Manifest.permission.READ_EXTERNAL_STORAGE)
    }
    private fun canRead(permission:String)=checkSelfPermission(permission)==android.content.pm.PackageManager.PERMISSION_GRANTED
    private fun requestImages(){
        requestPermissions(imagePermissions,8)
    }
    private fun showPicker(){
        val grid=picker ?: return
        val allowed=imagePermissions.any{canRead(it)}
        display(grid.build(allowed,allowed && !canRead(imagePermissions.first())))
    }
    private fun choose(kind:ImportKind){
        if(picker!=null)return
        picker=ImportGrid(this,::goBack,::browseFiles,::requestImages,kind,{if(kind==ImportKind.BATCH)batchOptions(it.map{photo->LocalPhoto(photo.name,photo.uri)})else openBoard(null,it)}){item,direct->
            picker?.remember()
            if(kind==ImportKind.STRIP)openStrip(null,item)
            else load(item.uri,direct=direct,knownName=item.name)
        }
        showPicker()
        if(imagePermissions.none{canRead(it)} && !prefs.getBoolean("requestedImages",false)){
            prefs.edit().putBoolean("requestedImages",true).apply()
            requestImages()
        }
    }
    override fun onRequestPermissionsResult(code:Int,permissions:Array<out String>,results:IntArray){
        super.onRequestPermissionsResult(code,permissions,results)
        if(code==8 && picker!=null && pending==null)showPicker()
    }
    private fun browseFiles(){
        picker?.remember()
        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply{
            putExtra(Intent.EXTRA_LOCAL_ONLY,true)
            addCategory(Intent.CATEGORY_OPENABLE);type="*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true)
        },7)
    }
    @Deprecated("System document picker")
    override fun onActivityResult(requestCode:Int,resultCode:Int,data:Intent?) {
        super.onActivityResult(requestCode,resultCode,data)
        if(requestCode==REQUEST_RECIPE){
            if(resultCode==RESULT_OK && hasPhoto && !atHome)data?.data?.let(::recognizeRecipe)
            return
        }
        if(requestCode==73 && resultCode==RESULT_OK && data!=null){
            val key=data.getStringExtra("cacheKey") ?: return
            if(!key.matches(Regex("camera-[a-f0-9-]{36}")))return
            val local=java.io.File(cacheDir,key)
            if(local.isFile)load(Uri.fromFile(local),direct=true,knownName=data.getStringExtra("name"),transfer=local)
            return
        }
        if(requestCode!=7 || resultCode!=RESULT_OK || data==null)return
        val uris=data.clipData?.let{clip->(0 until clip.itemCount).mapNotNull{clip.getItemAt(it).uri}} ?: listOfNotNull(data.data)
        if(uris.isEmpty())return
        val grid=picker ?: return load(uris.first())
        waiting("正在读取照片列表")
        grid.fromFiles(uris){count->
            if(!isDestroyed && !isFinishing && grid===picker){
                waiting()
                showPicker()
                if(count==0)message("请选择支持的照片或 RAW 文件")
                else if(grid.kind in listOf(ImportKind.BOARD,ImportKind.BATCH) && count>MAX_COLLAGE)message("已选前 12 张，可点选调整")
                else if(count<uris.size)message("已跳过无法读取或不支持的文件")
            }
        }
    }
    private var atHome=true
    private var homePage=0
    private val homeSelection=GallerySelection()
    private var homeGallery:Gallery?=null
    private var pending:Pipeline?=null
    private var pendingName=""
    private var pendingRaw:Bitmap?=null
    private var pendingMatches=listOf<Entry>()
    private var pendingSample=false
    private val mainThread=Handler(Looper.getMainLooper())
    private var queued:Edit?=null
    @Volatile private var saveError:String?=null
    private val autoTask=Runnable{persist()}
    private var savedStatus:TextView?=null
    private fun schedule(){
        if(atHome || project==null)return
        savedStatus?.text="保存中"
        mainThread.removeCallbacks(autoTask)
        mainThread.postDelayed(autoTask,165)
    }
    private fun persist(){
        mainThread.removeCallbacks(autoTask)
        val entry=project ?: return
        if(atHome)return
        if(collagePage!=null || stripPage!=null){
            persistLayout(entry)
            return
        }
        if(!hasPhoto)return
        val state=edit
        if(queued==state && saveError==null){
            if(entry.edit==state)savedStatus?.text="已自动保存"
            return
        }
        queued=state
        val p=pipeline
        worker.execute{
            try{
                val saved=archive.save(p,entry,entry.fileName,state)
                saveError=null
                ui{if(project?.dir==entry.dir){
                    project=saved
                    if(state==edit)savedStatus?.text="已自动保存"
                }}
            }catch(t:Throwable){
                saveError=t.message ?: "请检查手机存储空间"
                ui{if(project?.dir==entry.dir){
                    queued=null;savedStatus?.text="保存失败"
                    message("自动保存失败，请检查存储空间")
                }}
            }
        }
    }
    override fun onStart(){
        super.onStart()
        folds.start()
    }
    override fun onStop(){
        folds.stop()
        super.onStop()
    }
    override fun onResume(){
        super.onResume()
        val config=resources.configuration
        if(palette.dark!=appearance.dark(config))refreshAppearance(config)
        else if(picker!=null && pending==null && busyMessage.isEmpty())showPicker()
    }
    override fun onWindowFocusChanged(hasFocus:Boolean){
        super.onWindowFocusChanged(hasFocus)
        if(!hasFocus)endComparison()
    }
    override fun onPause(){
        endComparison()
        if(pending==null)picker?.remember()
        persist()
        super.onPause()
    }
    @Deprecated("Compatibility with Android 10–12")
    override fun onBackPressed(){goBack(system=true)}
    private fun goBack(system:Boolean=false){
        if(busyMessage.isNotBlank())return
        when{
            pending!=null->{
                val old=pending
                pending=null;pendingRaw=null;pendingMatches=emptyList()
                worker.execute{old?.close()}
                if(picker!=null)showPicker() else gallery()
            }
            picker!=null->{
                picker?.close();picker=null;gallery()
            }
            collagePage?.backToDesign()==true->return
            stripPage?.preview==true->stripPage?.closePreview()
            atHome->if(homeGallery?.back()!=true)finish()
            system && tab==2 && !portraitNav.root->backPortrait()
            else->leaveEditor()
        }
    }
    private fun leaveEditor(){
        persist()
        waiting("正在更新画廊")
        cancelPreview()
        val p=pipeline
        worker.execute{
            val error=saveError
            if(error==null)p.close()
            ui{
                waiting()
                if(error!=null){
                    notice("项目尚未保存",error+"。检查存储后再次返回即可重试。")
                }else{
                    atHome=true;hasPhoto=false;original=null;project=null;queued=null
                    if(::picture.isInitialized){picture.before=null;picture.after=null}
                    collagePage=null;stripPage=null;queuedLayout=null;savedStatus=null
                    history.clear();future.clear();thumbnails.clear()
                    homePage=0
                    gallery()
                }
            }
        }
    }
    private var batchSource:Edit?=null
    private var batchName=""
    private fun batchStart(){
        waiting("正在读取本地项目")
        worker.execute{
            val projects=archive.list(false).filter{it.collage==null && it.strip==null}
            val saved=archive.list(true).filterNot{it.portraitPreset}
            ui{
                waiting()
                sheet("批量处理"){dlg->
                    paragraph("用一张照片或一个预设作为参考。也可以直接批量导出已有项目。")
                    cta("按各自的调整导出项目"){
                        dlg.dismiss();batchSource=null;batchName="原项目";batchTargets(projects)
                    }
                    for(group in listOf(saved,projects)){
                        if(group.isEmpty())continue
                        put(label(if(group===saved)"我的预设" else "参考项目",14,tones.text,true).apply{gravity=Gravity.START},FILL,44)
                        for(entry in group){
                            val r=row().apply{background=tap()}
                            if(!entry.preset)r.put(ImageView(this@StudioActivity).apply{
                                scaleType=ImageView.ScaleType.CENTER_CROP
                                setImageBitmap(entry.art())
                            },45,45)
                            r.space(12)
                            r.put(label(entry.name,14,tones.text).apply{
                                gravity=Gravity.START or Gravity.CENTER_VERTICAL;isSingleLine=true;ellipsize=TextUtils.TruncateAt.END
                            },0,FILL,1f)
                            r.put(icon(R.drawable.ic_chevron_right,"以此为参考",tones.muted,17,33),33,33)
                            r.setOnClickListener{
                                dlg.dismiss()
                                batchSource=entry.edit;batchName=entry.name
                                val others=projects.filter{it.dir!=entry.dir}
                                sheet("同步到…"){dialog->
                                    if(others.isNotEmpty())cta("选择已有项目"){dialog.dismiss();batchTargets(others)}
                                    cta("从手机相册多选"){dialog.dismiss();choose(ImportKind.BATCH)}
                                }
                            }
                            put(r,FILL,56)
                        }
                    }
                }
            }
        }
    }
    private fun batchTargets(items:List<Entry>){
        val selection=linkedSetOf<Entry>()
        sheet("选择项目"){dlg->
            if(items.isEmpty()){paragraph("当前没有可批量处理的照片项目。");return@sheet}
            val header=row()
            val next=header.option("下一步",true){
                if(selection.isEmpty()){message("请先选择项目");return@option}
                dlg.dismiss()
                batchOptions(selection.map{LocalPhoto(it.fileName,Uri.fromFile(it.original),it)})
            }
            val cells=mutableListOf<CheckBox>()
            header.put(header.option("全选 / 取消",false){
                val all=selection.size!=items.size
                cells.forEach{it.isChecked=all}
            },0,36,1f)
            header.put(next,0,36,1f);put(header,FILL,44)
            for(group in items.chunked(3)){
                val r=row()
                group.forEach{entry->
                    val tile=FrameLayout(this@StudioActivity).apply{pad(2,2)}
                    val image=ImageView(this@StudioActivity).apply{
                        scaleType=ImageView.ScaleType.CENTER_CROP;setImageBitmap(entry.art())
                    }
                    tile.addView(image,FrameLayout.LayoutParams(FILL,FILL))
                    val selected=CheckBox(this@StudioActivity).apply{
                        contentDescription=entry.name
                        setOnCheckedChangeListener{_,on->
                            if(on)selection.add(entry)else selection.remove(entry)
                            image.alpha=if(on).53f else 1f
                            next.text="下一步  "+selection.size
                        }
                    }
                    cells.add(selected)
                    tile.addView(selected,FrameLayout.LayoutParams(WRAP,WRAP,Gravity.TOP or Gravity.END))
                    tile.setOnClickListener{selected.toggle()}
                    r.put(tile,0,102,1f)
                }
                repeat(3-group.size){r.space(weight=1f)}
                put(r,FILL,104)
            }
        }
    }
    private fun batchOptions(photos:List<LocalPhoto>){
        val source=batchSource
        val groups=mutableSetOf(AdjustmentSet.LIGHT,AdjustmentSet.BALANCE,AdjustmentSet.COLOR,AdjustmentSet.DETAIL,AdjustmentSet.FILM)
        val output=defaultOutput
        val quality=defaultQuality
        sheet("批量处理  ·  "+photos.size+" 张"){dlg->
            if(source!=null){
                paragraph("参考「"+batchName+"」。仅复制所选项目。自动蒙版逐张识别，跳过手绘、构图和人像精修。")
                AdjustmentSet.entries.chunked(2).forEach{pair->
                    val r=row()
                    pair.forEach{g->
                        r.put(CheckBox(this@StudioActivity).apply{
                            text=g.title;textSize=13f;setTextColor(tones.text);isChecked=g in groups
                            setOnCheckedChangeListener{_,on->if(on)groups.add(g)else groups.remove(g)}
                        },0,44,1f)
                    }
                    put(r,FILL,44)
                }
                paragraph(if(photos.first().entry==null)"保存会创建独立的新项目。" else "保存前会记录原项目版本，可在历史调整中恢复。")
            }
            fun launch(save:Boolean,export:Boolean){
                dlg.dismiss()
                worker.execute{
                    val errors=mutableListOf<String>()
                    var saved=0
                    val exported=mutableListOf<Uri>()
                    for((i,item) in photos.withIndex()){
                        if(isDestroyed)break
                        ui{waiting("本机处理 "+(i+1)+" / "+photos.size)}
                        try{
                            Pipeline(applicationContext).use{pipe->
                                pipe.load(item.uri,item.name)
                                val base=item.entry?.edit ?: pipe.withLens(Edit(library.original),prefs,true)
                                val state=if(source==null)base else base.synchronize(source,groups)
                                if(state.people.isEmpty() && portraitKeys.any{state.levels[it]!=0}){
                                    val raw=pipe.render(Edit(library.original))
                                    try{pipe.marks=pipe.findPortrait(raw).points}finally{raw.recycle()}
                                }
                                if(save){archive.save(pipe,item.entry,item.name,state,true);saved++}
                                if(export)exported.addAll(pipe.export(state,output,quality).uris)
                            }
                        }catch(t:Throwable){errors+=item.name+" · "+(t.message ?: "处理失败")}
                    }
                    ui{
                        batchSource=null;picker?.close();picker=null;gallery()
                        exportResult("批量处理结果",listOfNotNull(if(save)"已保存 "+saved+" 个项目" else null,
                            if(export)"已导出 "+exported.size+" 张到系统相册" else null,
                            if(errors.isEmpty())null else errors.joinToString("\n")).joinToString("\n"),exported,output)
                    }
                }
                waiting("准备本机处理")
            }
            if(source!=null){
                cta("仅保存项目"){launch(true,false)}
                cta("保存项目并导出 "+output.title){launch(true,true)}
            }
            cta("仅导出 "+output.title+" · 保留原项目"){launch(false,true)}
        }
    }
    private fun deleteProjects(dirs:List<File>){
        if(dirs.isEmpty() || busyMessage.isNotEmpty())return
        sheet("删除 ${dirs.size} 个项目？"){dialog->
            paragraph("将永久删除这些项目的本地副本和编辑记录。系统相册、相机中的原片和已导出的照片都会保留。")
            put(row().apply{
                put(label("取消",16,tones.text,true).apply{
                    background=tap(tones.raised,16)
                    setOnClickListener{dialog.dismiss()}
                },0,48,1f)
                space(12)
                put(label("确认删除",16,tones.base,true).apply{
                    background=tap(tones.danger,16)
                    setOnClickListener{
                        dialog.dismiss()
                        if(busyMessage.isNotEmpty())return@setOnClickListener
                        waiting("正在删除项目")
                        worker.execute{
                            val failed=archive.deleteProjects(dirs)
                            ui{
                                homeSelection.clear()
                                if(failed.isNotEmpty()){
                                    homeSelection.begin()
                                    homeSelection.selected.addAll(failed)
                                }
                                gallery()
                                if(failed.isEmpty())message("已删除 ${dirs.size} 个项目")
                                else notice("部分项目未删除","已删除 ${dirs.size-failed.size} 个项目，${failed.size} 个项目删除失败。请检查本地存储后重试。")
                            }
                        }
                    }
                },0,48,1f)
            },FILL,52)
        }
    }
    private fun gallery(){
        atHome=true
        worker.execute{
            val dirs=archive.index()
            ui{if(atHome && pending==null && picker==null){
                val g=Gallery(this,archive,worker,{openExisting(it)},{manage(it)},::choose,::openCamera,
                    {load(null)},::about,{exportDialog(true)},::batchStart,{homePage=it},homeSelection,::deleteProjects)
                display(g.build(dirs,homePage))
                homeGallery=g
                waiting()
            }}
        }
    }
    @Suppress("DEPRECATION")
    private fun openCamera() {
        startActivityForResult(Intent(this,CameraActivity::class.java),73)
    }
    private fun openExisting(entry:Entry){
        when{
            entry.collage!=null->openBoard(entry,emptyList())
            entry.strip!=null->openStrip(entry,null)
            else->load(Uri.fromFile(entry.original),entry)
        }
    }
    private fun versions(){
        val active=project ?: return
        persist()
        waiting("正在读取调整记录")
        worker.execute{
            val list=archive.previous(active)
            ui{
                waiting()
                sheet("历史调整"){dlg->
                    if(list.isEmpty())paragraph("调整后会在这里保留之前的版本。")
                    else paragraph("保留最近 24 次调整。恢复时也会保存当前版本。")
                    for(item in list){
                        val r=row().apply{
                            background=tap(tones.raised,10);pad(9)
                            put(ImageView(this@StudioActivity).apply{
                                setImageBitmap(item.art());scaleType=ImageView.ScaleType.CENTER_CROP
                                background=round(tones.base,6);clipToOutline=true
                            },52,52)
                            space(12)
                            val caption=col()
                            caption.put(label(item.stamp(true),14,tones.text,true))
                            caption.put(label(pipeline.dimensions(item.edit.geometry)+"  ·  "+item.edit.masks.size+" 层蒙版",12,tones.muted))
                            put(caption,0,WRAP,1f)
                            put(label("恢复",14,tones.accent))
                            setOnClickListener{
                                dlg.dismiss()
                                sheet("恢复这次调整？"){d->
                                    put(ImageView(this@StudioActivity).apply{setImageBitmap(item.art())},FILL,232)
                                    cta("恢复到 "+item.stamp(true)){d.dismiss();restore(item.edit)}
                                }
                            }
                        }
                        put(r,FILL,68);space(h=7)
                    }
                }
            }
        }
    }
    private fun restore(state:Edit){
        val raw=original ?: return
        waiting("正在恢复调整")
        worker.execute{
            try{
                val p=if(portrait==null && portraitKeys.any{state.levels[it]!=0})pipeline.findPortrait(raw) else null
                if(p!=null)pipeline.marks=p.points
                if(state.masks.isNotEmpty())pipeline.ensureMasks(raw)
                ui{
                    if(p!=null)portrait=p
                    waiting();picture.reset();commit(state)
                }
            }catch(t:Throwable){ui{waiting();notice("恢复失败",t.message.orEmpty())}}
        }
    }
    private fun confirmPage(){
        val p=pending ?: return
        val page=col().apply{setBackgroundColor(tones.base)}
        val head=row()
        head.put(icon(R.drawable.ic_arrow_left,"返回画廊",tones.text,22,42).apply{setOnClickListener{goBack()}},42,42)
        head.put(label("导入预览",17,tones.text,true),0,44,1f)
        head.space(42)
        page.put(head,FILL,55)
        val image=ImageView(this).apply{setImageBitmap(pendingRaw);scaleType=ImageView.ScaleType.FIT_CENTER;pad(12)}
        val details=col().apply{pad(18);setBackgroundColor(tones.panel)}
        page.workspace(image,details,if(pendingMatches.isEmpty())147 else 177,190)
        details.space(h=12)
        details.put(label(pendingName,16,tones.text,true).apply{isSingleLine=true;ellipsize=TextUtils.TruncateAt.MIDDLE},FILL,29)
        details.put(label(listOf(p.device,p.resolution).filter{it.isNotBlank()}.joinToString("   ·   "),13,tones.muted),FILL,24)
        if(pendingMatches.isNotEmpty())details.put(label("这张照片已有 "+pendingMatches.size+" 个项目",13,tones.accent),FILL,30)
        details.space(h=10)
        details.put(label("导入照片",17,tones.base,true).apply{
            background=tap(tones.action,27)
            setOnClickListener{
                importSelected()
            }
        },FILL,54)
        details.space(h=18)
        display(page)
    }
    private fun importSelected(){
        if(pendingMatches.isEmpty())acceptImport(null)
        else sheet("这张照片已导入过"){dlg->
            paragraph("打开历史项目继续调整，或用同一张原片开启新项目。")
            for(item in pendingMatches){
                val r=row().apply{
                    background=tap(tones.raised,11);pad(10)
                    put(ImageView(this@StudioActivity).apply{setImageBitmap(item.art());scaleType=ImageView.ScaleType.CENTER_CROP},54,54)
                    space(12)
                    val words=col()
                    words.put(label("打开历史项目",15,tones.accent,true))
                    words.put(label(item.name+" · "+item.stamp(),12,tones.muted).apply{
                        isSingleLine=true;ellipsize=TextUtils.TruncateAt.END
                    })
                    put(words,0,WRAP,1f)
                    put(icon(R.drawable.ic_chevron_right,"打开",tones.muted,19,24),24,24)
                    setOnClickListener{dlg.dismiss();acceptImport(item)}
                }
                put(r,FILL,76);space(h=7)
            }
            cta("开启新项目"){dlg.dismiss();acceptImport(null)}
        }
    }
    private fun acceptImport(entry:Entry?){
        val p=pending ?: return
        val raw=pendingRaw ?: return
        waiting(if(entry==null)"正在建立项目" else "正在打开历史项目")
        worker.execute{
            try{activate(p,raw,entry?.fileName ?: pendingName,entry,pendingSample)}
            catch(t:Throwable){ui{waiting();notice("无法打开项目",t.message.orEmpty())}}
        }
    }
    private fun load(uri:Uri?,entry:Entry?=null,direct:Boolean=false,knownName:String?=null,transfer:java.io.File?=null) {
        if(busyMessage.isNotEmpty()){transfer?.delete();return}
        waiting(if(entry!=null)"正在打开项目" else "正在读取照片")
        cancelPreview()
        val candidate=Pipeline(applicationContext)
        worker.execute{
            try{
                val name=knownName ?: entry?.fileName ?: if(uri==null)"海边的傍晚.jpg" else
                    contentResolver.query(uri,arrayOf(OpenableColumns.DISPLAY_NAME),null,null,null)
                        ?.use{if(it.moveToFirst())it.getString(0) else null} ?: uri.lastPathSegment.orEmpty()
                try{candidate.load(uri,name)}finally{transfer?.delete()}
                val raw=candidate.render(Edit(library.original))
                if(entry!=null)activate(candidate,raw,name,entry,false)
                else{
                    val matches=archive.matches(candidate)
                    ui{
                        pending=candidate;pendingRaw=raw;pendingName=name;pendingMatches=matches;pendingSample=uri==null
                        waiting()
                        confirmPage()
                        if(direct)importSelected()
                    }
                }
            }catch(t:Throwable){
                candidate.close()
                ui{waiting();notice("无法打开照片",t.message ?: "请检查文件格式和存储空间")}
            }
        }
    }
    private fun activate(candidate:Pipeline,raw:Bitmap,name:String,entry:Entry?,demo:Boolean){
        val next=entry?.edit ?: candidate.withLens(Edit(library.original),prefs,true)
        val face=if(next.people.isEmpty() && portraitKeys.any{next.levels[it]!=0})candidate.findPortrait(raw) else null
        if(face!=null)candidate.marks=face.points
        if(next.masks.isNotEmpty())candidate.ensureMasks(raw)
        val base=if(next.geometry==Geometry())raw else candidate.render(Edit(library.original,geometry=next.geometry))
        val current=if(next==Edit(library.original))base else candidate.render(next)
        val saved=archive.list(true)
        val active=entry ?: archive.save(candidate,null,name,next)
        val pins=candidate.centers
        val old=pipeline
        pipeline=candidate
        old.close()
        ui {
            picker?.close();picker=null
            pending=null;pendingRaw=null;pendingMatches=emptyList()
            original=raw;comparison=next.geometry;presets=saved;project=active
            sourceNumber++;thumbnails.clear()
            fileName=name;cameraName=candidate.device;resolution=candidate.resolution;sample=demo
            history.clear();future.clear()
            edit=next;queued=next;saveError=null;prior=null;portrait=face;loadingPortrait=false
            who=0;portraitPresets=false;resetPointer()
            lastTools.clear();lastParameters.clear();stripOffsets.clear()
            group="精选";tab=1;parameter=1;section=LIGHT;portraitNav=PortraitNavigation();selection=next.masks.keys.minOrNull() ?: -1
            painting=false;showMask=false;transformTool=0
            hasPhoto=true;atHome=false
            layout()
            brush.pins=pins.mapValues{screenAt(it.value)}
            picture.reset();picture.before=base;picture.after=current
            if(histogram)render(false)
            waiting()
        }
    }
    private fun thumbnail(f:Film,target:ImageView) {
        if(!hasPhoto)return
        val id=sourceNumber
        val pass=thumbPass.get()
        worker.execute {
            if(pass!=thumbPass.get())return@execute
            try {
                val art=pipeline.render(Edit(f),3)
                ui {if(id==sourceNumber){thumbnails[f.id]=art;target.setImageBitmap(art)}}
            }catch(_:Exception){ /* The full editor reports errors for the selected preset. */ }
        }
    }
    // Keep a single pending request. Let completed drag frames reach the display even
    // when the next pointer event arrived during native rendering.
    private var drawing=false
    private var requested=false
    private var requestFull=false
    private val refine=Runnable{
        if(hasPhoto && !atHome && busyMessage.isEmpty()){
            requestFull=true
            requested=true
            dispatchPreview()
        }
    }
    private fun cancelPreview(){
        endComparison(resume=false)
        ticket.incrementAndGet()
        mainThread.removeCallbacks(refine)
        requested=false
    }
    private fun render(quick:Boolean) {
        if(!hasPhoto || atHome)return
        mainThread.removeCallbacks(refine)
        requestFull=false
        requested=true
        dispatchPreview()
        if(!quick)mainThread.postDelayed(refine,75)
    }
    private fun dispatchPreview(){
        if(drawing || !requested || !hasPhoto || atHome)return
        drawing=true
        requested=false
        val id=ticket.get()
        val compareTool=temporary
        val state=compareTool?.state ?: edit
        val graph=histogram || section==CURVE || levelsCard?.isShown==true
        val alert=if(histogram)warnings else 0
        val focus=loupe
        val size=dp(129)
        val highlighted=if(showMask)layer else -1
        val full=requestFull
        val compare=compareTool==null && full && state.geometry!=comparison
        val raw=original
        val p=pipeline
        worker.execute{
            try{
                if(id!=ticket.get())return@execute
                val b=p.render(state,if(full)1 else 2,highlighted)
                val spectrum=if(graph)Distribution(b,alert and 1!=0,alert and 2!=0)else null
                val crop=if(focus!=null && full)p.inspect(state,focus,size)else null
                val marks=p.centers
                val base=if(!compare)null else if(state.geometry==Geometry())raw
                    else p.render(Edit(library.original,geometry=state.geometry))
                ui{
                    val current=id==ticket.get() && hasPhoto && pipeline===p && !atHome
                    if(current && temporary===compareTool && (!full || (temporary?.state ?: edit)==state) &&
                        highlighted==(if(showMask)layer else -1)){
                        if(compareTool==null){
                            brush.pins=marks.mapValues{screenAt(it.value)}
                            picture.after=b
                        }else picture.parameterPreview=b
                        scope.graph=spectrum
                        levelsCard?.current=spectrum
                        if(crop!=null && focus==loupe)scope.lens=crop
                        scope.invalidate()
                        if(base!=null){picture.before=base;comparison=state.geometry}
                    }else{
                        b.recycle()
                        if(base!==raw)base?.recycle()
                    }
                }
            }catch(t:Throwable){ui{if(ticket.get()==id)message(t.message ?: "渲染失败")}}
            finally{ui{drawing=false;dispatchPreview()}}
        }
    }
    private fun detect() {
        if(loadingPortrait)return
        val base=original ?: return
        val id=sourceNumber
        loadingPortrait=true
        worker.execute {
            try {
                val p=pipeline.findPortrait(base)
                pipeline.marks=p.points
                ui {
                    if(id==sourceNumber){
                        portrait=p;loadingPortrait=false
                        if(tab==2 || inPortraitPresets)refresh()
                    }
                }
            } catch(t:Throwable) {
                ui {
                    loadingPortrait=false
                    if(tab==2 || inPortraitPresets){portrait=Portrait();refresh()}
                    notice("人像识别失败",t.message ?: "请重试")
                }
            }
        }
    }
    private fun sheet(title:String,fixedHeader:Boolean=false,content:LinearLayout.(Dialog)->Unit) {
        val dialog=Dialog(this)
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)
        val scroll=ScrollView(this).apply{isVerticalScrollBarEnabled=false}
        val body=col().apply{pad(22,18)}
        val contentArea=if(fixedHeader)col() else body
        scroll.addView(contentArea)
        dialog.setContentView(if(fixedHeader)body else scroll)
        dialog.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            setGravity(Gravity.BOTTOM)
        }
        fun bind(){
            body.removeAllViews()
            body.background=round(tones.panel,22)
            val header=row()
            header.put(label(title,20,tones.text,true).apply{gravity=Gravity.CENTER_VERTICAL},0,40,1f)
            header.put(icon(R.drawable.ic_x,"关闭",tones.muted,20,36).apply{setOnClickListener{dialog.dismiss()}},36,36)
            body.put(header,FILL,42)
            body.space(h=9)
            if(fixedHeader){
                contentArea.removeAllViews()
                body.put(scroll,FILL)
            }
            contentArea.content(dialog)
            dialog.window?.apply{
                tones.applyTo(this,sheet=true)
                setDimAmount(if(tones.dark).62f else .34f)
                setLayout(minOf(resources.displayMetrics.widthPixels,dp(510)),WRAP)
            }
        }
        dialogs[dialog]=::bind
        dialog.setOnDismissListener{dialogs.remove(dialog)}
        bind()
        dialog.show()
    }
    private fun LinearLayout.paragraph(s:String){
        put(label(s,14,tones.muted).apply {gravity=Gravity.START;setLineSpacing(dp(5).toFloat(),1f)},FILL)
        space(h=14)
    }
    private fun LinearLayout.cta(text:String,action:()->Unit) {
        space(h=8)
        put(label(text,16,tones.base,true).apply{background=tap(tones.action,24);setOnClickListener{action()}},FILL,48)
    }
    private fun notice(title:String,text:String)=sheet(title){dlg->paragraph(text);cta("知道了"){dlg.dismiss()}}
    private fun details()=sheet(edit.film.name){dlg->
        paragraph(edit.film.credit+"\n"+fileName+"   "+resolution+if(cameraName.isBlank())"" else "\n"+cameraName)
        paragraph("双指缩放，双击放大或复位。长按照片查看原图，长按胶片收藏，点调节数值恢复默认值。")
        if(edit.film.id!=0)cta(if(edit.film.id.toString() in stars)"取消收藏" else "收藏这款胶片"){favorite(edit.film);dlg.dismiss()}
    }
    private fun about()=sheet("青遇光影   /   iCyan Film"){dlg->
        val version=packageManager.getPackageInfo(packageName,0).versionName.orEmpty()
        releaseHistoryEntry(version){
            val notes=runCatching { releaseNotes() }.getOrDefault(emptyList())
            val expanded=mutableSetOf(version)
            sheet("版本更新记录",fixedHeader=true){
                if(notes.isEmpty())paragraph("无法读取版本记录。")
                notes.forEach { releaseCard(it,version,expanded) }
            }
        }
        paragraph("本机处理  ·  76 款胶片\n支持 DNG、NEF、CR2、CR3、ARW 等相机文件，兼容性取决于机型和压缩方式。")
        paragraph("照片编辑、人物与场景识别、预设均可在本机离线使用。使用「相机导入」时，按提示授权设备直连相机。点直方图看曝光，点 1:1 检查原寸细节。横滑工具栏或点右侧放大镜查找工具，长按调色分组可暂时关闭该组效果。")
        paragraph("导入和编辑时自动保存，画廊每页 3 列 4 行，左右翻页查看历史项目。点编辑页上方时钟可以恢复旧版。调色和人像预设可以分别套用。选择「识别参数图」可从新版参数图保存预设。")
        paragraph("双指缩放，长按预览查看原图。点照片尺寸查看当前胶片来源，长按胶片即可收藏。点齿轮切换外观或设置默认格式，长按导出可单次另存或复制原文件。")
        paragraph("导出时可以选择 14 种相框。在「水印」里点字体或纹理设置字形、字距和材质。胶片日期优先读取照片拍摄日期。")
        paragraph("样片摄影  Eva Navarro · Pexels\n胶片  RawTherapee / Emulsion Presets\n显影  LibRaw 0.22.3 · 人像  MediaPipe")
        put(label("开源组件与许可",14,tones.accent).apply {
            background=tap(tones.raised)
            setOnClickListener{
                dlg.dismiss()
                sheet("第三方许可") {
                    for(f in listOf("credits","camera-licenses","film-credits","emulsion-license","lucide-license","libraw","cddl","jpeg","apache","scene-license","afterframe","oswald-license","caveat-license","dseg-license")+artFiles.map{it+"-license"}){
                        runCatching{assets.open(f+".txt").bufferedReader().use{it.readText()}}.getOrNull()?.let{paragraph(it)}
                    }
                }
            }
        },FILL,44)
        cta("打开内置样片"){dlg.dismiss();if(atHome)load(null)}
    }
    private val defaultOutput:Output get()=Output.entries.firstOrNull {
        it!=Output.ORIGINAL && it.name==prefs.getString("output",Output.JPEG.name)
    } ?: Output.JPEG
    private val defaultQuality get()=prefs.getInt("jpeg",95).coerceIn(1,100)
    private fun LinearLayout.appearanceControls(){
        val header=row()
        header.put(brandIcon(),28,28)
        header.space(8)
        header.put(label("外观",15,tones.text,true))
        header.space(weight=1f)
        header.put(label(if(tones.dark)"墨黑 · 浅青" else "暖白 · 琥珀橙",12,tones.muted))
        put(header,FILL,31)
        space(h=6)
        val modes=row()
        for(mode in Appearance.entries){
            val active=appearance==mode
            val color=if(active)tones.base else tones.text
            if(mode!=Appearance.SYSTEM)modes.space(7)
            modes.put(row().apply{
                gravity=Gravity.CENTER
                background=tap(if(active)tones.action else tones.raised,13)
                put(icon(mode.glyph,"",color,17,20),20,20)
                space(4)
                put(label(mode.title,13,color,active).apply{
                    isSingleLine=true
                    setAutoSizeTextTypeUniformWithConfiguration(10,13,1,android.util.TypedValue.COMPLEX_UNIT_SP)
                })
                isSelected=active
                contentDescription=mode.title
                setOnClickListener{
                    if(appearance!=mode){
                        appearance=mode
                        prefs.edit().putString("appearance",mode.name).apply()
                        refreshAppearance(resources.configuration)
                        syncLauncherIcon(mode,resources.configuration)
                    }
                }
            },0,45,1f)
        }
        put(modes,FILL)
        space(h=21)
        put(View(this@StudioActivity).apply{setBackgroundColor(tones.divider)},FILL,1)
        space(h=12)
        put(label("默认导出格式",15,tones.text,true).apply{gravity=Gravity.CENTER_VERTICAL},FILL,38)
    }

    private fun exportDialog(settings:Boolean){
        var selected=defaultOutput
        var draftQuality=defaultQuality
        sheet(if(settings)"设置" else "本次另存为"){dlg->
            if(settings)appearanceControls() else paragraph("输出尺寸  "+outSize+"   ·   不改变默认设置")
            val list=col()
            put(list,FILL)
            val quality=row()
            val qualityLabel=label("画质  "+draftQuality,13)
            val adjustment=Dial(this@StudioActivity).apply{
                value=draftQuality
                change={v,_->draftQuality=v.coerceAtLeast(1);qualityLabel.text="画质  "+draftQuality}
            }
            quality.put(qualityLabel,77)
            quality.put(adjustment,0,44,1f)
            put(quality,FILL,48)
            val hint=label("",12,tones.muted).apply {gravity=Gravity.START;setLineSpacing(dp(4).toFloat(),1f)}
            space(h=7);put(hint,FILL);space(h=8)
            fun redraw(){
                list.removeAllViews()
                val formats=listOf(Output.JPEG,Output.PNG16,Output.PNG8,Output.TIFF) +
                    if(settings) emptyList() else listOf(Output.ORIGINAL)
                formats.forEach { output->
                    val active=selected==output
                    val option=row().apply{
                        pad(14)
                        background=tap(if(active)tones.selected else tones.raised,13)
                        put(label(output.title,15,if(active)tones.accent else tones.text,true),WRAP)
                        space(14)
                        put(label(output.detail,13,if(active)tones.accent else tones.muted).apply{gravity=Gravity.CENTER_VERTICAL},0,FILL,1f)
                        if(active)put(icon(R.drawable.ic_check,"已选择",tones.accent,19,22),22,22)
                        setOnClickListener{selected=output;redraw()}
                    }
                    list.put(option,FILL,52);list.space(h=7)
                }
                quality.visibility=if(selected==Output.JPEG)View.VISIBLE else View.GONE
                hint.text=when(selected){
                    Output.ORIGINAL->"保留原始文件与元数据，保存至 Download/iCyanFilm。"
                    Output.TIFF->(if(hasPhoto)"约 "+pipeline.tiffMiB(edit.geometry)+" MiB · " else "")+"保存至 Download/iCyanFilm。部分相册不支持 TIFF 预览。"
                    else->"另存至 Pictures/iCyanFilm。在成片预览里可设置拍摄信息。"
                }
            }
            redraw()
            cta(if(settings)"保存导出设置" else "下一步") {
                dlg.dismiss()
                val q=adjustment.value.coerceAtLeast(1)
                if(settings){
                    prefs.edit().putString("output",selected.name).putInt("jpeg",q).apply()
                    message("默认格式已设为 "+selected.title+" · "+if(selected==Output.JPEG)"画质 "+q else selected.detail)
                } else if(selected==Output.ORIGINAL)savePhoto(selected,q) else printPage(selected,q)
            }
        }
    }
    private val boardFiles by lazy{BoardFiles(applicationContext)}
    private var collagePage:CollagePage?=null
    private var stripPage:StripPage?=null
    private var queuedLayout:Entry?=null

    private fun showLayoutProject(){
        val page=collagePage?.build() ?: requireNotNull(stripPage).build()
        savedStatus=collagePage?.status ?: stripPage?.status
        if(saveError!=null)savedStatus?.text="保存失败"
        display(page)
    }

    private fun enterLayout(entry:Entry){
        picker?.close();picker=null
        project=entry
        edit=entry.edit
        queuedLayout=entry;saveError=null
        hasPhoto=false;atHome=false
        showLayoutProject()
        waiting()
    }

    private fun openBoard(entry:Entry?,items:List<LibraryPhoto>){
        if(busyMessage.isNotBlank())return
        picker?.remember()
        waiting("正在准备拼图")
        worker.execute{
            try{
                val (saved,images)=if(entry==null)archive.createBoard(boardFiles,items)
                    else entry to boardFiles.previews(entry)
                pipeline.close()
                pipeline=Pipeline(applicationContext)
                ui{
                    collagePage=CollagePage(this,requireNotNull(saved.collage),images,::goBack,
                        {printPage(defaultOutput,defaultQuality)},{exportDialog(true)},
                        {current,apply->input("拼图标题",current,done=apply)},::schedule)
                    enterLayout(saved)
                }
            }catch(t:Throwable){ui{waiting();notice("无法创建拼图",t.message ?: "请检查照片与存储空间")}}
        }
    }
    private fun openStrip(entry:Entry?,item:LibraryPhoto?){
        if(busyMessage.isNotBlank())return
        waiting("正在准备拆图")
        val p=Pipeline(applicationContext)
        worker.execute{
            try{
                val name=entry?.fileName ?: requireNotNull(item).name
                p.load(entry?.let{Uri.fromFile(it.original)} ?: requireNotNull(item).uri,name)
                require(p.width>=2){"图片宽度不足"}
                val selection=entry?.strip ?: suggestedStrip(p.width,p.height)
                val photo=Edit(library.original)
                val image=p.render(photo)
                val saved=entry ?: archive.createStrip(p,name,selection,p.render(photo,3))
                pipeline.close()
                pipeline=p
                ui{
                    stripPage=StripPage(this,image,p.width,p.height,selection,
                        ::goBack,::saveStrip,::shareStrip,::schedule).also{it.format=defaultOutput}
                    enterLayout(saved)
                }
            }catch(t:Throwable){
                p.close()
                ui{waiting();notice("无法拆图",t.message.orEmpty())}
            }
        }
    }
    private fun layoutSnapshot(entry:Entry)=entry.copy(edit=edit,collage=collagePage?.data,strip=stripPage?.selection)
    private fun sameLayout(a:Entry?,b:Entry)=a?.dir==b.dir && a.edit==b.edit && a.collage==b.collage && a.strip==b.strip
    private fun persistLayout(entry:Entry){
        val next=layoutSnapshot(entry)
        if(sameLayout(queuedLayout,next) && saveError==null){
            if(sameLayout(entry,next))savedStatus?.text="已自动保存"
            return
        }
        queuedLayout=next
        val images=collagePage?.images
        val p=pipeline
        worker.execute{
            try{
                val saved=if(next.collage!=null)archive.saveBoard(entry,next.collage,next.edit,requireNotNull(images))
                    else{
                        val thumb=p.render(next.edit,3)
                        try{archive.saveLayout(next,thumb)}finally{thumb.recycle()}
                    }
                saveError=null
                ui{if(project?.dir==entry.dir){
                    project=saved
                    if(sameLayout(saved,layoutSnapshot(saved)))savedStatus?.text="已自动保存"
                }}
            }catch(t:Throwable){
                saveError=t.message ?: "请检查存储空间"
                ui{if(project?.dir==entry.dir){queuedLayout=null;savedStatus?.text="保存失败";message("自动保存失败")}}
            }
        }
    }
    private fun shareStrip(){
        val strip=stripPage ?: return
        val pages=strip.pages
        val format=strip.format
        val quality=defaultQuality
        val pipe=pipeline
        prepareShare(format.mime,"分享拆图",pages.size){i->
            PhotoShare.prepare(applicationContext,"iCyan_"+(i+1).toString().padStart(2,'0'),format.ext,format.mime){
                pipe.encodePart(pages[i],format,quality,it)
            }
        }
    }
    private fun saveStrip(){
        val strip=stripPage ?: return
        if(busyMessage.isNotBlank())return
        persist()
        val pages=strip.pages
        val note=pages.first().let{"每张 "+it.width+" × "+it.height+"，按从左到右编号。"}
        val format=strip.format
        waiting("正在拆分照片")
        worker.execute{
            try{
                val path=pipeline.exportParts(pages,format,defaultQuality){index->
                    ui{status.text="正在保存 "+index+" / "+pages.size}
                }
                ui{waiting();exportResult("已保存 "+pages.size+" 张照片",path.path+"\n"+note,path.uris,format)}
            }catch(t:Throwable){ui{waiting();notice("拆图失败",t.message.orEmpty())}}
        }
    }

    private fun printPage(initial:Output,quality:Int){
        if(busyMessage.isNotEmpty())return
        val photo=edit
        val collage=collagePage?.data
        val images=collagePage?.images
        val entry=project
        if(collage!=null)persist()
        cancelPreview()
        waiting("正在生成成片预览")
        worker.execute{
            try{
                if(collage!=null){
                    pipeline.close()
                    val composite=boardFiles.compose(requireNotNull(entry),collage,requireNotNull(images))
                    try{pipeline.loadBoard(composite)}finally{composite.recycle()}
                }
                val image=pipeline.render(photo)
                val thumb=pipeline.render(photo,3)
                ui{waiting();printDialog(image,thumb,initial,quality)}
            }catch(t:Throwable){ui{waiting();notice("预览失败",t.message.orEmpty())}}
        }
    }
    private fun chooseType(style:Finish,apply:(Finish)->Unit){
        sheet("水印字体"){picker->
            val groups=listOf(listOf(7,8,9,10),listOf(11,12,13,14,3,4),listOf(0,1,2,5,6))
            val titles=listOf("中文艺术","英文艺术","基础与数字")
            val tabs=row()
            val cards=col()
            put(tabs,FILL,44)
            put(cards,FILL)
            fun show(group:Int){
                tabs.removeAllViews();cards.removeAllViews()
                titles.forEachIndexed{j,name->tabs.put(tabs.option(name,j==group){show(j)},0,34,1f)}
                for(i in groups[group]){
                    val active=style.font==i
                    val preview=when{
                        i==5->"26  12  31"
                        group==0->"青遇光影"
                        else->"iCyan Film"
                    }
                    val item=row().apply{
                        pad(11);background=tap(if(active)tones.selected else tones.raised,11)
                        val name=when(i){9->"站酷庆科黄油";14->"Playfair Display";else->fontNames[i]}
                        put(label(name,13,if(active)tones.accent else tones.muted,true).apply{
                            gravity=Gravity.CENTER_VERTICAL;isSingleLine=true
                        },98,FILL)
                        put(label(preview,if(group==0)29 else if(i==13)20 else 23,if(active)tones.accent else tones.text).apply{
                            typeface=pipeline.frames.lettering.fonts[i]
                            isSingleLine=true
                            setAutoSizeTextTypeUniformWithConfiguration(12,if(group==0)30 else 24,1,android.util.TypedValue.COMPLEX_UNIT_SP)
                        },0,FILL,1f)
                        put(label(if(active)"✓" else "",16,tones.accent),21,FILL)
                        setOnClickListener{
                            if(i==5 && style.text.any{it.isLetter()})message("数码管适用于日期和数字")
                            else{
                                picker.dismiss()
                                apply(style.copy(font=i,text=style.text.ifBlank{preview}))
                            }
                        }
                    }
                    cards.put(item,FILL,60);cards.space(h=6)
                }
            }
            show(groups.indexOfFirst{style.font in it}.coerceAtLeast(0))
            paragraph("英文艺术字体用于拉丁字母和数字。缺少的字形由系统字体补齐。")
        }
    }
    @Suppress("DEPRECATION")
    private fun printDialog(image:Bitmap,thumb:Bitmap,initial:Output,quality:Int){
        val dialog=Dialog(this,tones.style)
        val outer=col().apply{setBackgroundColor(tones.base)}
        outer.setOnApplyWindowInsetsListener{v,wi->
            if(Build.VERSION.SDK_INT>=35){
                val b=wi.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                v.setPadding(b.left,b.top,b.right,b.bottom)
            }
            wi
        }
        val fields=pipeline.capture
        var style=edit.finish
        var effects=false
        var page=0
        var format=initial
        var q=quality
        val swatches=Swatches(thumb)
        val preview=PrintPreview(this,image,pipeline.frames,fields,swatches).apply{
            this.style=style
            contentDescription="成片预览，拖动放置水印"
            update={style=it;edit=edit.copy(finish=it)}
        }
        val share=label("分享",14,tones.accent,true).apply{
            background=tap(tones.raised,19)
            setOnClickListener{
                val snapshot=edit.copy(finish=style)
                val pipe=pipeline
                val output=format
                val amount=q
                prepareShare(output.mime,"分享成片"){ _->
                    PhotoShare.prepare(applicationContext,"iCyan_Film",output.ext,output.mime){
                        pipe.encode(snapshot,output,amount,it)
                    }
                }
            }
        }
        val save=label("保存",14,tones.base,true).apply{
            background=tap(tones.action,19)
            setOnClickListener{
                dialog.dismiss()
                edit=edit.copy(finish=style)
                savePhoto(format,q)
            }
        }
        val close=icon(R.drawable.ic_x,"返回编辑",tones.text,21,40).apply{setOnClickListener{dialog.dismiss()}}
        val title=label("成片预览",17,tones.text,true)
        val head=row().apply{
            pad(12)
            put(close,40,40)
            space(6)
            title.gravity=Gravity.CENTER_VERTICAL
            title.fitControl(12)
            put(title,0,FILL,1f)
            put(share,62,38)
            space(8)
            put(save,68,38)
        }
        outer.put(head,FILL,54)
        val view=col().apply{pad(14,6)}
        val dims=label("",12,tones.muted)
        view.put(preview,FILL,0,1f)
        view.put(dims,FILL,36)
        val dock=col().apply{setBackgroundColor(tones.panel)}
        val host=row()
        val sub=col()
        dock.put(host,FILL,46);dock.put(sub,FILL,0,1f)
        val workspace=outer.workspace(view,dock,244,285)
        val thumbnails=mutableMapOf<Int,Bitmap>()
        fun updatePreview(){
            edit=edit.copy(finish=style)
            preview.style=style
            val m=pipeline.mount(edit.copy(finish=style))
            dims.text=m.w.toString()+" × "+m.h+"    ·    "+format.title+"  "+when(format){
                Output.JPEG->q.toString()
                Output.PNG8->"8 位"
                else->"16 位"
            }
        }
        fun redraw(){
            updatePreview()
            host.removeAllViews();sub.removeAllViews()
            host.pad(12)
            listOf("相框","水印","输出设置").forEachIndexed{i,name->
                host.put(host.option(name,i==page){page=i;redraw()},0,32,1f)
            }
            fun rule(title:String,v:Int,change:(Int)->Unit){
                val r=row().apply{pad(17)}
                val valueLabel=label(v.toString(),13,tones.accent)
                r.put(label(title,13,tones.text),62,FILL)
                r.put(Dial(this).apply{
                    value=v
                    this.change={n,_->change(n);valueLabel.text=n.toString();updatePreview()}
                },0,FILL,1f)
                r.put(valueLabel,42,FILL)
                sub.put(r,FILL,42)
            }
            when(page){
                0->{
                    val cards=row().apply{pad(11)}
                    val strip=strip(cards)
                    frameOrder.forEach{i->
                        val name=frameNames[i]
                        val active=style.frame==i
                        val art=thumbnails.getOrPut(i){pipeline.frames.preview(thumb,Finish(frame=i),fields,swatches)}
                        val card=col().apply{
                            gravity=Gravity.CENTER
                            pad(5,4)
                            background=tap(if(active)tones.selected else tones.raised,10)
                            put(ImageView(this@StudioActivity).apply{
                                setImageBitmap(art);scaleType=ImageView.ScaleType.FIT_CENTER
                            },FILL,0,1f)
                            put(label(name,12,if(active)tones.accent else tones.text,true),FILL,24)
                            setOnClickListener{style=style.copy(frame=i);redraw()}
                        }
                        cards.put(card,88,FILL);cards.space(7)
                        if(active)strip.post{strip.scrollTo((card.left+card.right-strip.width)/2,0)}
                    }
                    sub.put(strip,FILL,0,1f)
                    val bar=row().apply{pad(14)}
                    val hasInfo=fields.camera.isNotBlank() || fields.parameters.isNotBlank() || fields.lens.isNotBlank()
                    bar.put(label(if(hasInfo)listOf(fields.camera,fields.parameters).filter{it.isNotBlank()}.joinToString("\n")
                        else if(collagePage!=null)"拼图不附带单张照片的拍摄参数" else "原片没有可用的拍摄参数",12,tones.muted).apply{
                        gravity=Gravity.CENTER_VERTICAL;maxLines=2;ellipsize=TextUtils.TruncateAt.END
                    },0,FILL,1f)
                    bar.put(bar.option(if(style.info && hasInfo)"✓ 拍摄信息" else "拍摄信息",style.info && hasInfo){
                        if(hasInfo){style=style.copy(info=!style.info);redraw()}else message("这张原片没有可显示的参数")
                    },97,33)
                    sub.put(bar,FILL,62)
                }
                1->{
                    val enabled=style.text.isNotBlank()
                    fun datePicker(candidate:Finish){
                        val date=runCatching{
                            java.time.LocalDate.parse("20"+candidate.text.trim().replace(' ','-'))
                        }.getOrElse{java.time.LocalDate.now()}
                        val picker=DatePickerDialog(this,{_,year,month,day->
                            style=candidate.copy(text=String.format(Locale.US,"%02d %02d %02d",year%100,month+1,day))
                            redraw()
                        },date.year,date.monthValue-1,date.dayOfMonth)
                        picker.setTitle(if(fields.date.isBlank())"无拍摄日期，请选择" else "选择水印日期")
                        picker.show()
                    }
                    fun editor(){
                        if(style.mark==2 && enabled)datePicker(style)
                        else input("编辑水印文字",style.text.ifBlank{"iCyan Film"}){v->
                            style=style.copy(text=v,font=if(style.font==5 && v.any{it.isLetter()})0 else style.font)
                            redraw()
                        }
                    }
                    if(effects){
                        val head=row().apply{pad(12)}
                        head.put(head.option("‹  返回水印",true){effects=false;redraw()},95,32)
                        head.put(label("纹理与字距",15,tones.text,true),0,FILL,1f)
                        head.put(head.option("重置",false){style=style.copy(texture=0,strength=80,spacing=50);redraw()},95,32)
                        sub.put(head,FILL,39)
                        val tray=row().apply{pad(10)}
                        val scroller=strip(tray)
                        textureNames.forEachIndexed{i,name->
                            val active=style.texture==i
                            val button=tray.option(name,active){
                                style=style.copy(texture=i)
                                redraw()
                            }
                            tray.put(button,62,34)
                            if(active)scroller.post{scroller.scrollTo((button.left+button.right-scroller.width)/2,0)}
                        }
                        sub.put(scroller,FILL,43)
                        rule("纹理强度",style.strength){style=style.copy(strength=it)}
                        rule("字距",style.spacing){style=style.copy(spacing=it)}
                        sub.put(label(if(style.texture==0)"选一种纹理，再调整强度" else "强度越低，越接近原字色",12,tones.muted),FILL,26)
                    }else{
                        val bar=row().apply{pad(10)}
                        val slider=strip(bar)
                        for(i in listOf(-1,1,2,7,3,4,5,6,0)){
                            val active=if(i<0)!enabled else enabled && i==style.mark
                            val button=bar.option(if(i<0)"无" else markNames[i],active){
                                when{
                                    i<0->{style=Finish(frame=style.frame,info=style.info,keepExif=style.keepExif);redraw()}
                                    i==0->input("自定义水印",if(style.mark==0 && enabled)style.text else "iCyan Film"){v->
                                        style=style.copy(text=v,mark=0,font=if(style.font==5 && v.any{it.isLetter()})0 else style.font)
                                        redraw()
                                    }
                                    i==2 && fields.date.isBlank()->datePicker(style.withMark(2,fields))
                                    else->{style=style.withMark(i,fields);redraw()}
                                }
                            }
                            bar.put(button,if(i<0)44 else 78,34)
                            if(active)slider.post{slider.scrollTo((button.left+button.right-slider.width)/2,0)}
                        }
                        sub.put(slider,FILL,38)
                        val options=row().apply{pad(12)}
                        val textButton=options.option(if(!enabled)"＋ 文字" else if(style.mark==2)"改日期" else "改文字",true){editor()}
                        options.put(textButton,0,32,.81f)
                        options.space(6)
                        options.put(options.option("字体 · "+fontNames[style.font],true){
                            chooseType(style){next->style=next;redraw()}
                        },0,32,1.26f)
                        options.space(6)
                        options.put(options.option("纹理 · "+textureNames[style.texture],true){
                            if(!enabled)input("添加文字后设置纹理","青遇光影"){v->
                                style=style.copy(text=v)
                                effects=true
                                redraw()
                            } else {effects=true;redraw()}
                        },0,32,1f)
                        sub.put(options,FILL,37)
                        val inkRow=row().apply{pad(12)}
                        inks.forEachIndexed{i,color->
                            inkRow.put(FrameLayout(this).apply{
                                contentDescription=listOf("白色","墨黑","淡青","桃粉","胶片橙","浅金")[i]
                                addView(View(this@StudioActivity).apply{background=round(color,15,if(i==style.color)tones.accent else tones.divider)},
                                    FrameLayout.LayoutParams(dp(23),dp(23),Gravity.CENTER))
                                if(i==style.color)addView(label("✓",12,if(i==1)Color.WHITE else Color.BLACK,true),FrameLayout.LayoutParams(FILL,FILL))
                                setOnClickListener{style=style.copy(color=i);redraw()}
                            },28,FILL)
                        }
                        inkRow.put(label(if(enabled)"点按或拖动放置水印" else "选择样式或输入文字",11,tones.muted),0,FILL,1f)
                        sub.put(inkRow,FILL,36)
                        rule("大小",style.size){style=style.copy(size=it)}
                        rule("不透明度",style.alpha){style=style.copy(alpha=it)}
                    }
                }
                2->{
                    val options=row().apply{pad(8)}
                    listOf(Output.JPEG,Output.PNG8,Output.PNG16,Output.TIFF).forEachIndexed{i,out->
                        options.put(options.option(listOf("JPG","PNG 8","PNG 16","TIFF")[i],format==out){
                            format=out;redraw()
                        },0,34,1f)
                    }
                    sub.put(options,FILL,44)
                    if(format==Output.JPEG)rule("画质",q){q=maxOf(1,it)}
                    if(format!=Output.TIFF && collagePage==null){
                        sub.put(sub.option(if(style.keepExif)"✓ 保留拍摄参数" else "不写入拍摄参数",style.keepExif){
                            style=style.copy(keepExif=!style.keepExif);redraw()
                        },FILL,37)
                    }
                    sub.put(label(if(collagePage!=null)"拼图不写入单张照片的 EXIF 或位置信息。" else if(format==Output.TIFF)"TIFF 仅在相框显示参数，文件不写入 EXIF。"
                        else "可保留机型、镜头、日期与曝光参数，不复制 GPS。\n项目中的调整会自动保存。",12,tones.muted).apply{pad(12);setLineSpacing(dp(4).toFloat(),1f)},FILL,0,1f)
                }
            }
        }
        redraw()
        dialog.setContentView(outer)
        dialog.window?.let{tones.applyTo(it)}
        dialogs[dialog]={
            dialog.window?.let{tones.applyTo(it)}
            outer.setBackgroundColor(tones.base)
            dock.setBackgroundColor(tones.panel)
            workspace.rebind()
            close.setColorFilter(tones.text)
            title.setTextColor(tones.text)
            share.background=tap(tones.raised,19)
            share.setTextColor(tones.accent)
            save.background=tap(tones.action,19)
            save.setTextColor(tones.base)
            dims.setTextColor(tones.muted)
            redraw()
        }
        dialog.setOnDismissListener{
            dialogs.remove(dialog)
            if(!isDestroyed && !isFinishing)render(false)
        }
        dialog.show()
        dialog.window?.setLayout(FILL,FILL)
    }
    private fun shareImages(uris:List<Uri>,mime:String,title:String){
        try{
            startActivity(Intent.createChooser(PhotoShare.intent(uris,mime),title))
        }catch(_:ActivityNotFoundException){
            notice("无法分享","没有应用可以接收此格式。可改用 JPG 或 PNG。")
        }catch(_:Exception){
            notice("无法分享","请重试，或先保存到相册再分享。")
        }
    }
    // A cancelled encode may still be finishing on the native worker.
    // Stop before the next page and keep only files given to the chooser.
    private fun prepareShare(mime:String,title:String,count:Int=1,encode:(Int)->Uri){
        if(busyMessage.isNotEmpty())return
        val cancelled=AtomicBoolean()
        lateinit var progress:Dialog
        sheet("正在准备分享"){dlg->
            progress=dlg
            put(ProgressBar(this@StudioActivity,null,android.R.attr.progressBarStyleHorizontal).apply{
                isIndeterminate=true
                indeterminateTintList=android.content.res.ColorStateList.valueOf(tones.accent)
            },FILL,12)
        }
        progress.setOnDismissListener{dialogs.remove(progress);cancelled.set(true)}
        worker.execute{
            val outputs=mutableListOf<Uri>()
            fun discard(){outputs.forEach{uri->runCatching{contentResolver.delete(uri,null,null)}}}
            try{
                for(i in 0 until count){
                    if(cancelled.get()){discard();return@execute}
                    outputs+=encode(i)
                }
                runOnUiThread{
                    if(!progress.isShowing || isFinishing || isDestroyed){discard();return@runOnUiThread}
                    progress.dismiss()
                    shareImages(outputs,mime,title)
                }
            }catch(t:Throwable){
                discard()
                ui{
                    if(!progress.isShowing)return@ui
                    progress.dismiss()
                    notice("分享准备失败",t.message ?: "请检查剩余空间后重试")
                }
            }
        }
    }
    private fun exportResult(title:String,summary:String,uris:List<Uri>,format:Output){
        if(uris.isEmpty() || format==Output.ORIGINAL){notice(title,summary);return}
        sheet(title){dlg->
            paragraph(summary)
            put(row().apply{
                put(label("完成",15,tones.text,true).apply{
                    background=tap(tones.raised,22)
                    setOnClickListener{dlg.dismiss()}
                },0,46,1f)
                space(10)
                put(label(if(uris.size==1)"分享" else "分享 "+uris.size+" 张",15,tones.base,true).apply{
                    background=tap(tones.action,22)
                    setOnClickListener{shareImages(uris,format.mime,"分享成片")}
                },0,46,1.4f)
            },FILL)
        }
    }
    private fun savePhoto(format:Output,quality:Int){
        if(busyMessage.isNotEmpty())return
        val snapshot=edit
        persist()
        waiting("正在保存 "+format.title+" · "+outSize)
        worker.execute {
            try {
                val file=pipeline.export(snapshot,format,quality)
                ui{
                    waiting()
                    val info=if(saveError==null)"项目已自动保存到画廊。" else "本地项目自动保存失败，请检查存储空间。"
                    exportResult("照片已保存",file.path+"\n\n"+info,file.uris,format)
                }
            }catch(t:Throwable){ui {waiting();notice("照片导出失败",t.message ?: "请检查剩余空间")}}
        }
    }
    override fun onDestroy() {
        dialogs.keys.toList().forEach{it.dismiss()}
        dialogs.clear()
        picker?.close();picker=null
        super.onDestroy()
        cancelPreview()
        mainThread.removeCallbacks(autoTask)
        worker.execute{pending?.close();pipeline.close()}
        worker.shutdown()
    }
}
