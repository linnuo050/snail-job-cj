/*
 * Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
 * This source file is part of the Cangjie project, licensed under Apache-2.0
 * with Runtime Library Exception.
 *
 * See https://cangjie-lang.cn/pages/LICENSE for license information.
 */
// Modifications (C) 2025 Yesokim | Changes: Modified package declaration. | Apache-2.0
// Local modifications for SnailJob Cangjie client; see vendor/h2c/UPSTREAM.md.
package snailjob_h2c

import stdx.encoding.url.URL

public interface HttpRequestHandler {
    func handle(ctx: HttpContext): Unit
}

public class FuncHandler <: HttpRequestHandler {
    public FuncHandler(let handler: (HttpContext) -> Unit) {}

    /**
     * handle the http request
     *
     * @param ctx request context
     */
    public func handle(ctx: HttpContext): Unit {
        handler(ctx)
    }
}

public class NotFoundHandler <: HttpRequestHandler {
    /**
     * handle the http request with Not Found response
     *
     * @param ctx request context
     */
    public func handle(ctx: HttpContext): Unit {
        notFound(ctx)
    }
}

public func notFound(ctx: HttpContext): Unit {
    handleError(ctx, HttpStatusCode.STATUS_NOT_FOUND)
}

/**
 * handle error
 *
 * @param ctx request context.
 * @param code response status code.
 */
public func handleError(ctx: HttpContext, code: UInt16): Unit {
    let text = STATUS_TEXT.get(code) ?? ""
    ctx.responseBuilder.status(code).header("content-type", "text/plain; charset=utf-8").body("${code} ${text}")
}

public class OptionsHandler <: HttpRequestHandler {
    /**
     * handle the http OPTION request
     *
     * @param ctx request context
     */
    public func handle(ctx: HttpContext): Unit {
        ctx.responseBuilder.header("allow", "OPTIONS, GET, HEAD, POST, PUT, DELETE").header("content-length", "0")
    }
}

public class RedirectHandler <: HttpRequestHandler {
    // The url that will set in Location header
    private var url: String

    // The status code of redirection
    private let code: UInt16

    private var isFullUrl: Bool = false

    /*
     * constructor of RedirectHandler
     *
     * @param url the url set in the response's Location header
     * @param code the response's status code
     *
     * @throws HttpException, if the url is Empty
     *  or the code is not a 3XX code.
     */
    public init(url: String, code: UInt16) {
        if (code >= 400 || code < 300 || code == HttpStatusCode.STATUS_NOT_MODIFIED) {
            throw HttpException("Status code should be 3xx besides 304.")
        }
        if (url.size == 0) {
            throw HttpException("Redirect url cannot be empty.")
        }
        this.code = code
        // resolve url path
        var tmp = URL.parse(url)
        var path = canonicalPath(tmp.path)
        tmp = tmp.replace(path: path)
        if (!tmp.hostName.isEmpty()) {
            isFullUrl = true
        }
        this.url = tmp.toString()
    }

    /*
     * Send a redirect response through ctx
     *
     * @param ctx request context.
     */
    public func handle(ctx: HttpContext): Unit {
        var redirectUrl = url
        if (!isFullUrl && redirectUrl[0] != 47) { // r'/'
            redirectUrl = pathSplit(ctx.request.url.path) + redirectUrl
        }
        redirect(ctx, redirectUrl, code)
    }
}

/**
 * write redirect response
 * body is like <a href="http://..."">STATUS</a>
 */
func redirect(ctx: HttpContext, url: String, code: UInt16): Unit {
    ctx.responseBuilder.status(code)
    ctx.responseBuilder.header("location", url)
    // 304 don't have body 
    if (code != HttpStatusCode.STATUS_NOT_MODIFIED) {
        if (let Some(text) <- STATUS_TEXT.get(code)) {
            let body = StringBuilder("<a href=\"")
            body.append(htmlReplace(url))
            body.append("\">")
            body.append(text)
            body.append("</a>")
            ctx.responseBuilder.body(body.toString())
        }
    }
}

/*
 * Intercept the path of the last slash (/).
 */
func pathSplit(str: String): String {
    var index = str.size - 1
    while (index >= 0 && str[index] != 47) { // r'/'
        index--
    }
    return str[..index + 1]
}

/*
 * Replace special characters in str.
 */
func htmlReplace(str: String): String {
    let sb = StringBuilder()
    for (char in str.runes()) {
        match (char) {
            case r'>' => sb.append("&gt;")
            case r'<' => sb.append("&lt;")
            case r'&' => sb.append("&amp;")
            case r'\"' => sb.append("&#34;")
            case r'\'' => sb.append("&#39;")
            case _ => sb.append(char)
        }
    }
    return sb.toString()
}
