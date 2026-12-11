package com.mint.podencomusic

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.LinearLayout
import android.widget.TextView

/**
 * 用系统 WebView 走 B站官方网页登录，登录成功后把 Cookie 交回 Flutter 侧。
 *
 * 为什么单独开一个 Activity 而不是在 Flutter 里嵌 WebView：这样不用引任何
 * 第三方 WebView 插件，也不吃 Flutter 的渲染层 —— 登录页是原生页面，
 * 键盘、极验滑块、文件选择这些系统交互都按原生方式走。
 *
 * 拿 Cookie 只能走 [CookieManager]：B站的 `SESSDATA` 是 HttpOnly 的，
 * `document.cookie` 读不到。这里读 `www` / `api` / `passport` 三个域名再按
 * 名字合并，是因为不同子域下发的条目并不完全一致。
 *
 * 登录成功的判定不监听 URL 跳转（中间会跳 bilibili:// scheme、还会过
 * 中间页），而是轮询 Cookie：出现 `SESSDATA` 即视为登录完成。
 */
class BiliLoginActivity : Activity() {

    companion object {
        const val EXTRA_COOKIE = "cookie"

        /**
         * 应用统一使用的 UA，由 Dart 侧随调用传进来。
         *
         * 登录窗口必须和之后应用自己发请求用同一个 UA：登录时留下的设备手印
         * 和请求时的手印对不上，是最容易被风控盯上的特征。
         */
        const val EXTRA_USER_AGENT = "userAgent"

        /** 官方登录页。 */
        private const val LOGIN_URL = "https://passport.bilibili.com/login"

        /** 登录页整个加载失败时的退路：从首页的登录入口进。 */
        private const val HOME_URL = "https://www.bilibili.com/"

        private const val POLL_MS = 700L
    }

    private lateinit var webView: WebView
    private val handler = Handler(Looper.getMainLooper())

    /** Dart 传过来的 UA；拿不到就沿系统 WebView 的默认值。 */
    private var userAgent: String? = null

    /** 已经交回结果或已取消，后续的回调一律忽略。 */
    private var finished = false

    /** 主文档加载失败过，避免在退路上反复重试。 */
    private var fellBack = false

    private val cookiePoller = object : Runnable {
        override fun run() {
            if (finished) return
            val cookie = readCookie()
            if (cookie != null) {
                finishWithCookie(cookie)
                return
            }
            handler.postDelayed(this, POLL_MS)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        userAgent = intent.getStringExtra(EXTRA_USER_AGENT)

        CookieManager.getInstance().setAcceptCookie(true)
        webView = newWebView()
        // 登录过程会经过 passport.bilibili.com 之类的独立域，第三方 cookie 必须放行
        CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true)

        setContentView(buildContentView())

        // 先清掉 WebView 里上一次登录留下的 Cookie 再开页面：否则轮询 0.7 秒内
        // 就读到旧的 SESSDATA，直接关窗交回旧账号 —— 想换号换不了，旧凭证失效
        // 后更是每次都「凭证已失效」。和 Windows 端每次清空 WebView2 目录一个道理。
        // 应用自己的登录态存在 Dart 侧，这里清的只是 WebView 的 Cookie 罐。
        CookieManager.getInstance().removeAllCookies {
            if (finished || isDestroyed) return@removeAllCookies
            CookieManager.getInstance().flush()
            webView.loadUrl(LOGIN_URL)
            handler.postDelayed(cookiePoller, POLL_MS)
        }
    }

    private fun newWebView(): WebView {
        val view = WebView(this)
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = true
            loadsImagesAutomatically = true
            cacheMode = WebSettings.LOAD_DEFAULT

            // 用应用的桌面 UA，不跟着系统 WebView 报移动 UA。代价是 B站会渲染
            // 桌面版布局（一千多像素宽），所以下面三个开关必须一起开：让整页
            // 缩放到屏幕宽度，否则手机上只能看到左上角一块。
            userAgent?.takeIf { it.isNotBlank() }?.let { applied ->
                userAgentString = applied
            }
            useWideViewPort = true
            loadWithOverviewMode = true
            setSupportZoom(true)
            builtInZoomControls = true
            displayZoomControls = false
        }
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(
                view: WebView,
                request: WebResourceRequest,
            ): Boolean = handleExternalScheme(request.url.toString())

            override fun onReceivedError(
                view: WebView,
                request: WebResourceRequest,
                error: WebResourceError,
            ) {
                super.onReceivedError(view, request, error)
                // 只处理主文档；子资源失败（图片、埋点）不影响登录
                if (request.isForMainFrame && !fellBack) {
                    fellBack = true
                    view.loadUrl(HOME_URL)
                }
            }
        }
        return view
    }

    /**
     * `bilibili://` / `intent://` 这类 scheme 交给系统处理，WebView 原地不动。
     * 返回 true 表示这个地址我们接管了，WebView 不要自己去加载。
     */
    private fun handleExternalScheme(url: String): Boolean {
        if (url.startsWith("http://") || url.startsWith("https://")) return false
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
        } catch (_: ActivityNotFoundException) {
            // 没装对应 App（比如 B站客户端）就什么也不做，停在当前页面
        }
        return true
    }

    private fun buildContentView(): View {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.WHITE)
        }

        val title = TextView(this).apply {
            text = "登录哔哩哔哩"
            textSize = 16f
            setTextColor(Color.parseColor("#1A1A1A"))
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val close = TextView(this).apply {
            text = "关闭"
            textSize = 14f
            setTextColor(Color.parseColor("#666666"))
            setPadding(dp(12), dp(8), dp(12), dp(8))
            setOnClickListener { cancelAndFinish() }
        }
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), 0, dp(8), 0)
            setBackgroundColor(Color.WHITE)
            addView(title)
            addView(close)
        }

        root.addView(
            bar,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(56)),
        )
        root.addView(
            webView,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f),
        )
        return root
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    /**
     * 读三个域的 cookie 合并成一条请求头。SESSDATA 缺失就不算登录成功 ——
     * 游客状态下也会有一堆 cookie，别把匿名会话当登录。
     */
    private fun readCookie(): String? {
        val manager = CookieManager.getInstance()
        val merged = LinkedHashMap<String, String>()
        for (host in listOf(
            "https://www.bilibili.com",
            "https://api.bilibili.com",
            "https://passport.bilibili.com",
        )) {
            val raw = manager.getCookie(host) ?: continue
            for (part in raw.split(';')) {
                val eq = part.indexOf('=')
                if (eq <= 0) continue
                val name = part.substring(0, eq).trim()
                val value = part.substring(eq + 1).trim()
                if (name.isNotEmpty() && value.isNotEmpty()) merged[name] = value
            }
        }
        if (merged["SESSDATA"].isNullOrEmpty()) return null
        return merged.entries.joinToString("; ") { "${it.key}=${it.value}" }
    }

    private fun finishWithCookie(cookie: String) {
        if (finished) return
        finished = true
        handler.removeCallbacksAndMessages(null)
        // 把内存里的 cookie 落盘，否则进程被杀后下次打开还得重新登录
        CookieManager.getInstance().flush()
        setResult(RESULT_OK, Intent().putExtra(EXTRA_COOKIE, cookie))
        finish()
    }

    private fun cancelAndFinish() {
        if (finished) return
        finished = true
        handler.removeCallbacksAndMessages(null)
        setResult(RESULT_CANCELED)
        finish()
    }

    @Suppress("DEPRECATION")
    override fun onBackPressed() {
        if (::webView.isInitialized && webView.canGoBack()) {
            webView.goBack()
        } else {
            cancelAndFinish()
        }
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        if (::webView.isInitialized) {
            (webView.parent as? ViewGroup)?.removeView(webView)
            webView.destroy()
        }
        super.onDestroy()
    }
}
