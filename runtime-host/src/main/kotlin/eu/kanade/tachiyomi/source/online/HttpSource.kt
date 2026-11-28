package eu.kanade.tachiyomi.source.online

import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.SMangaUpdate
import java.net.URI
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import mangashelf.host.HostServices
import okhttp3.Headers
import okhttp3.Call
import okhttp3.OkHttpClient
import okhttp3.Request
import rx.Observable

/** Functional HTTP source base supporting modern 1.6 suspend overrides and 1.3-1.5 RxJava extensions. */
abstract class HttpSource : CatalogueSource {
    protected val network = HostServices.current.network
    abstract val baseUrl: String
    open fun getHomeUrl(): String = baseUrl
    open val versionId: Int = 1
    override val id: Long by lazy {
        val key = "${name.lowercase(Locale.ROOT)}/$lang/$versionId"
        ByteBuffer.wrap(MessageDigest.getInstance("MD5").digest(key.toByteArray(Charsets.UTF_8))).long and Long.MAX_VALUE
    }

    // The pinned KeiSource ABI replaces this field during construction. Keep it
    // writable: mutating an instance final field is restricted on newer JVMs.
    @Suppress("PropertyName")
    private var `headers$delegate`: Lazy<Headers> = lazy { headersBuilder().build() }
    val headers: Headers get() = `headers$delegate`.value
    open val client: OkHttpClient by lazy { network.client }
    protected open fun headersBuilder(): Headers.Builder = Headers.Builder().set("User-Agent", HostServices.userAgent)
    override fun toString(): String = name
    override fun getFilterList(): FilterList = FilterList()
    override val supportsRelatedMangas: Boolean get() = false
    override val disableRelatedMangas: Boolean get() = false
    override val disableRelatedMangasBySearch: Boolean get() = false
    override suspend fun fetchRelatedMangaList(manga: SManga): List<SManga> =
        super<CatalogueSource>.fetchRelatedMangaList(manga)

    // Default RxJava 1.3-1.5 adapter hooks bridged onto the 1.6 suspend methods.
    open fun fetchPopularManga(page: Int): Observable<MangasPage> =
        throw UnsupportedOperationException("Source must override getPopularManga or fetchPopularManga")
    open fun fetchLatestUpdates(page: Int): Observable<MangasPage> =
        throw UnsupportedOperationException("Source must override getLatestUpdates or fetchLatestUpdates")
    open fun fetchSearchManga(page: Int, query: String, filters: FilterList): Observable<MangasPage> =
        throw UnsupportedOperationException("Source must override getSearchManga or fetchSearchManga")
    open fun fetchMangaDetails(manga: SManga): Observable<SManga> = Observable.just(manga)
    open fun fetchChapterList(manga: SManga): Observable<List<SChapter>> = Observable.just(emptyList())
    open fun fetchPageList(chapter: SChapter): Observable<List<Page>> = Observable.just(emptyList())
    open fun fetchImageUrl(page: Page): Observable<String> = Observable.fromCallable {
        imageRequest(page).url.toString()
    }

    override suspend fun getPopularManga(page: Int): MangasPage = withContext(Dispatchers.IO) {
        fetchPopularManga(page).toBlocking().first()
    }
    override suspend fun getLatestUpdates(page: Int): MangasPage = withContext(Dispatchers.IO) {
        fetchLatestUpdates(page).toBlocking().first()
    }
    override suspend fun getSearchManga(page: Int, query: String, filters: FilterList): MangasPage = withContext(Dispatchers.IO) {
        fetchSearchManga(page, query, filters).toBlocking().first()
    }
    override suspend fun getMangaUpdate(
        manga: SManga,
        chapters: List<SChapter>,
        fetchDetails: Boolean,
        fetchChapters: Boolean,
    ): SMangaUpdate = withContext(Dispatchers.IO) {
        val details = if (fetchDetails) fetchMangaDetails(manga).toBlocking().first() else manga
        val chapterList = if (fetchChapters) fetchChapterList(details).toBlocking().first() else chapters
        SMangaUpdate(details, chapterList)
    }
    override suspend fun getPageList(chapter: SChapter): List<Page> = withContext(Dispatchers.IO) {
        fetchPageList(chapter).toBlocking().first()
    }

    // Page.imageUrl may be relative and Page.url may carry source-owned refresh
    // metadata. Let the source construct its request, including token refresh.
    // Some imageRequest overrides perform synchronous HTTP, so keep them off
    // the caller's dispatcher while the enclosing source lease remains active.
    open suspend fun getImageUrl(page: Page): String = withContext(Dispatchers.IO) {
        fetchImageUrl(page).toBlocking().first()
    }

    protected open fun imageRequest(page: Page): Request = Request.Builder()
        .url(page.imageUrl ?: throw UnsupportedOperationException("This source must implement getImageUrl for unresolved image pages"))
        .headers(headers).get().build()

    /** Keep source image headers, cookies, interceptors and token refresh intact. */
    internal fun imageCall(page: Page): Call = client.newCall(imageRequest(page))

    fun SChapter.setUrlWithoutDomain(url: String) { this.url = withoutDomain(url) }
    fun SManga.setUrlWithoutDomain(url: String) { this.url = withoutDomain(url) }
    private fun withoutDomain(url: String): String {
        val uri = URI(url)
        require(!uri.isOpaque) { "Expected a hierarchical source URL" }
        return buildString {
            append(uri.rawPath ?: "")
            uri.rawQuery?.let { append('?'); append(it) }
            uri.rawFragment?.let { append('#'); append(it) }
        }
    }
    open fun getMangaUrl(manga: SManga): String = baseUrl + manga.url
    open fun getChapterUrl(chapter: SChapter): String = baseUrl + chapter.url
}
