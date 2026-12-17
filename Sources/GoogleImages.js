(() => {
    const thumbnailHost = /^(?:(?:encrypted-)?tbn\d*|t\d+)\.gstatic\.com$/i;
    const cardSelector = '[data-docid], [data-tbnid], [data-lpage], [data-ri], a[href*="imgurl="]';
    const viewerSelector = '[data-lhcontainer], [data-viewer-type], [data-sci][aria-hidden="false"]';
    const imageMetadata = /"([\w:-]{4,})"\s*,\s*\[\s*("(?:[^"\\]|\\.)*")\s*,\s*\d+\s*,\s*\d+\s*\]\s*,\s*\[\s*("(?:[^"\\]|\\.)*")\s*,\s*\d+\s*,\s*\d+\s*\]/g;
    const metadata = new Map();
    const previewURLs = new Map();
    const scannedScripts = new WeakMap();
    let activeToken;
    let observer;
    let latestPayload;
    let updateTimer;
    let lastUpdate = 0;
    let hasResults = false;
    let resultTiles = new Map();
    let detailSelection;

    function thumbnailKey(value) {
        if (!value || !/^https?:\/\//i.test(value)) return null;
        let url;
        try { url = new URL(value); } catch { return null; }
        if (!thumbnailHost.test(url.hostname)) return null;
        const key = url.searchParams.get('q');
        return key?.startsWith('tbn:') ? key.split(':', 2).join(':') : url.href;
    }

    function originalURL(value) {
        return typeof value === 'string' && /^https?:\/\//i.test(value) && !thumbnailKey(value);
    }

    function indexOriginals() {
        for (const script of document.scripts) {
            if (script.src) continue;
            const text = script.textContent;
            if (scannedScripts.get(script) === text.length) continue;
            scannedScripts.set(script, text.length);
            for (const match of text.matchAll(imageMetadata)) {
                let thumb, original;
                try {
                    thumb = JSON.parse(match[2]);
                    original = JSON.parse(match[3]);
                } catch { continue; }
                if (!originalURL(original) || thumb === original) continue;
                metadata.set(match[1], original);
                const key = thumbnailKey(thumb);
                if (key) {
                    previewURLs.set(match[1], thumb);
                    previewURLs.set(key, thumb);
                    if (key.startsWith('tbn:')) previewURLs.set(key.slice(4), thumb);
                }
                if (key) metadata.set(key, original);
                if (key?.startsWith('tbn:')) metadata.set(key.slice(4), original);
            }
        }

        for (const link of document.querySelectorAll('link[href*="imgurl="][href*="tbnid="]')) {
            const params = new URL(link.href).searchParams;
            const original = params.get('imgurl');
            if (originalURL(original)) metadata.set(params.get('tbnid'), original);
        }
    }

    function googleResultRedirect(anchor) {
        if (!anchor || !URL.canParse(anchor.href, document.baseURI)) return null;
        const destination = new URL(anchor.href, document.baseURI);
        const redirectHosts = ['www.google.com', 'google.com'];
        return destination.protocol === 'https:' && redirectHosts.includes(destination.hostname) &&
            destination.pathname === '/url' && (destination.searchParams.has('url') || destination.searchParams.has('q'))
            ? destination.href : null;
    }

    function sourcePage(img, card, params) {
        const annotated = (img.closest('[data-lpage]') || card?.querySelector('[data-lpage]'))?.getAttribute('data-lpage');
        const anchor = img.closest('a[href]');
        const destination = anchor && URL.canParse(anchor.href, document.baseURI)
            ? new URL(anchor.href, document.baseURI) : null;
        const href = googleResultRedirect(anchor)
            ? destination.searchParams.get('url') || destination.searchParams.get('q')
            : destination?.href;
        for (const value of [annotated, params?.get('imgrefurl'), href]) {
            if (!originalURL(value) || !URL.canParse(value, document.baseURI)) continue;
            const url = new URL(value, document.baseURI);
            if (url.hostname === location.hostname && ['/search', '/imgres', '/url'].includes(url.pathname)) continue;
            return url.href;
        }
        return googleResultRedirect(anchor);
    }

    function imageResult(img) {
        const sources = [img.currentSrc, img.getAttribute('data-src'), img.src];
        const inline = sources.find(src => src?.startsWith('data:image/') && src.length > 120 &&
            !(img.src === src && img.naturalWidth === 1 && img.naturalHeight === 1));
        const thumbKey = sources.map(thumbnailKey).find(Boolean);
        const anchor = img.closest('a[href]');
        const redirectCard = (thumbKey || inline) && googleResultRedirect(anchor) ? anchor : null;
        const card = img.closest('[data-docid][data-lpage]') || img.closest(cardSelector) || redirectCard;
        const thumb = inline || sources.find(src => thumbnailKey(src)) || sources.find(originalURL);

        if (!thumb || !card && !thumbKey) return null;
        if (img.width > 0 && img.width < 48 || img.height > 0 && img.height < 40) return null;
        if (!card && (img.width < 60 || img.height < 45)) return null;
        if (card && card.closest('[data-text-ad], [data-ad-client], [data-pla]')) return null;

        const link = img.closest('a[href*="imgurl="]') || card?.querySelector('a[href*="imgurl="]');
        const params = link ? new URL(link.href, document.baseURI).searchParams : null;
        const thumbnailID = img.closest('[data-tbnid]')?.getAttribute('data-tbnid') ||
            params?.get('tbnid');
        const documentID = img.closest('[data-docid]')?.getAttribute('data-docid');
        const originalAttributes = ['data-iurl', 'data-original', 'data-ou'];
        const direct = [
            params?.get('imgurl'),
            ...originalAttributes.map(name => img.getAttribute(name) || card?.getAttribute(name))
        ].find(originalURL);
        const original = direct || metadata.get(thumbnailID) || metadata.get(thumbKey) ||
            (thumbKey?.startsWith('tbn:') && metadata.get(thumbKey.slice(4))) ||
            metadata.get(documentID) || sources.find(src => src !== thumb && originalURL(src));

        // The inline placeholder and Google's linked thumbnail can have
        // different resolutions. Keep both, even if the publisher URL fails.
        const alternatives = new Set();
        const add = url => {
            if (url && url !== thumb && url !== original && /^https?:\/\//i.test(url)) alternatives.add(url);
        };
        for (const id of [thumbnailID, thumbKey, documentID]) add(previewURLs.get(id));
        for (const url of sources) if (thumbnailKey(url)) add(url);
        for (const entry of (img.srcset || img.getAttribute('data-srcset') || '').split(',')) {
            add(entry.trim().split(/\s+/)[0]);
        }
        return {
            id: thumbnailID || documentID || thumbKey || (thumb.length + ':' + thumb.slice(-128)),
            title: img.alt.trim(),
            thumbnail: thumb,
            original: original || null,
            alternatives: [...alternatives].slice(0, 3),
            sourcePage: sourcePage(img, card, params)
        };
    }

    function collect() {
        const seen = new Set();
        const matches = [];
        const tiles = new Map();
        for (const img of document.images) {
            const result = imageResult(img);
            if (!result || seen.has(result.id) || seen.has(result.thumbnail)) continue;
            seen.add(result.id);
            seen.add(result.thumbnail);
            matches.push(result);
            tiles.set(result.id, { img, result });
            if (matches.length === 6) break;
        }
        resultTiles = tiles;
        return matches;
    }

    function publish(results, challenge) {
        const payload = JSON.stringify({ token: activeToken, results, challenge });
        if (payload === latestPayload) return;
        latestPayload = payload;
        hasResults = results.length > 0;
        window.webkit.messageHandlers.fastPullResults.postMessage(payload);
    }

    function update() {
        clearTimeout(updateTimer);
        updateTimer = undefined;
        if (activeToken === undefined || detailSelection) return;
        lastUpdate = performance.now();
        const challenge = location.hostname === 'consent.google.com' ||
            location.pathname.startsWith('/sorry') ||
            !!document.querySelector('#captcha-form, form[action*="/sorry/"]');
        const results = challenge ? [] : collect();
        publish(results, challenge);
        if (results.some(result => !result.original || !result.alternatives.length)) {
            indexOriginals();
            publish(collect(), false);
        }
    }

    function scheduleUpdate() {
        if (updateTimer !== undefined) return;
        const wait = hasResults ? 35 - (performance.now() - lastUpdate) : 0;
        if (wait <= 0) update();
        else updateTimer = setTimeout(update, wait);
    }

    function imageParameters(url) {
        try { return new URL(url, location.href).searchParams; }
        catch { return new URLSearchParams(); }
    }

    function photoContext(tile, result) {
        const idAttributes = ['data-docid', 'data-tbnid'];
        const ids = new Set([result.id]);
        for (const attribute of idAttributes) {
            const value = tile.closest('[' + attribute + ']')?.getAttribute(attribute);
            if (value) ids.add(value);
        }
        const link = tile.closest('a[href*="imgurl="]');
        const params = imageParameters(link?.href);
        if (params.has('tbnid')) ids.add(params.get('tbnid'));
        return {
            ids,
            source: result.sourcePage || params.get('imgrefurl'),
            thumbnailPixels: tile.naturalWidth * tile.naturalHeight || tile.width * tile.height,
            existingImages: new Map(Array.from(document.images, img => [img, img.currentSrc || img.src])),
            existingLinks: new Set(Array.from(document.querySelectorAll('link[href*="imgurl="]'), link => link.href)),
            tile
        };
    }

    function selectedInPreview(ids) {
        const hash = new URLSearchParams(location.hash.slice(1));
        if (ids.has(hash.get('imgrc'))) return true;
        const encoded = hash.get('sv');
        if (!encoded) return false;
        try {
            const decoded = atob(encoded.replace(/-/g, '+').replace(/_/g, '/'));
            return [...ids].some(id => {
                const key = 'e-' + id;
                const index = decoded.indexOf(key);
                return index > 0 && decoded.charCodeAt(index - 1) === key.length;
            });
        } catch { return false; }
    }

    function absoluteImageSource(value) {
        if (!value || !URL.canParse(value, document.baseURI)) return null;
        const url = new URL(value, document.baseURI).href;
        return originalURL(url) ? url : null;
    }

    function appendLoadedPreview(urls, img, context) {
        if (img !== context.tile && img.complete && img.naturalWidth * img.naturalHeight >
            context.thumbnailPixels * 1.3 && !img.closest('[aria-hidden="true"]')) {
            context.photos.add(img);
        }
        for (const source of [img.getAttribute('data-src'), img.src, img.currentSrc]) {
            const url = absoluteImageSource(source);
            if (url) urls.add(url);
        }
        const candidates = [img.srcset, img.getAttribute('data-srcset')];
        for (const source of img.closest('picture')?.querySelectorAll('source[srcset]') ?? []) {
            candidates.push(source.srcset);
        }
        for (const srcset of candidates) {
            for (const entry of srcset?.split(',') ?? []) {
                const url = absoluteImageSource(entry.trim().split(/\s+/, 1)[0]);
                if (url) urls.add(url);
            }
        }
        const rendered = img.currentSrc || img.src;
        if (thumbnailKey(rendered) && img.naturalWidth * img.naturalHeight > context.thumbnailPixels) {
            urls.add(rendered);
        }
    }

    function largerImages(context) {
        context.photos = new Set();
        const urls = new Set();
        const sameSourceLinks = new Set();
        const selectedIDs = context.ids;
        for (const link of document.querySelectorAll('link[href*="imgurl="], a[href*="imgurl="][href*="tbnid="]')) {
            const params = imageParameters(link.href);
            const sameResult = selectedIDs.has(params.get('tbnid')) || selectedIDs.has(params.get('docid'));
            const freshLink = link.tagName === 'LINK' && !context.existingLinks.has(link.href);
            const sameSource = context.source && params.get('imgrefurl') === context.source;
            const original = params.get('imgurl');
            if (!originalURL(original)) continue;
            if (sameResult) {
                if (freshLink && params.has('tbnid')) selectedIDs.add(params.get('tbnid'));
                urls.add(original);
            } else if (freshLink && sameSource) {
                sameSourceLinks.add(original);
            }
        }

        if (!urls.size && sameSourceLinks.size === 1) urls.add(sameSourceLinks.values().next().value);
        for (const id of selectedIDs) {
            if (metadata.has(id)) urls.add(metadata.get(id));
        }
        // Google's detail panel can identify its selected result with data-id instead of data-docid.
        for (const panel of document.querySelectorAll('[data-id], [data-docid], [data-tbnid]')) {
            const panelID = panel.getAttribute('data-id') || panel.getAttribute('data-docid') ||
                panel.getAttribute('data-tbnid');
            if (!selectedIDs.has(panelID) || !panel.closest(viewerSelector) ||
                panel.closest('[aria-hidden="true"]')) continue;
            const links = [...panel.querySelectorAll('a[href]')];
            const source = context.source && links.find(link => link.href === context.source && link.querySelector('img'));
            const main = source || links.find(link => link.getAttribute('role') === 'link' &&
                !link.href.includes('/imgres') && link.querySelector('img'));
            const photo = main?.querySelector('img');
            if (photo) appendLoadedPreview(urls, photo, context);
            // Only offer unlinked viewer images for visual matching, never
            // treat their URLs as trusted originals for the full-screen view.
            else for (const img of panel.querySelectorAll('img')) {
                if (img !== context.tile && img.complete &&
                    img.naturalWidth * img.naturalHeight > context.thumbnailPixels * 1.3) context.photos.add(img);
            }
        }
        const activePreview = selectedInPreview(selectedIDs);
        const selectedLargeImage = 'img#irc_mi, img.sFlh5c, img.n3VNCb, img.r48jcc, [role="dialog"] img';
        for (const img of document.querySelectorAll(selectedLargeImage)) {
            const url = img.currentSrc || img.src;
            if (!url) continue;
            const container = img.closest('[data-tbnid], [data-docid], [data-id]');
            const id = container?.getAttribute('data-tbnid') || container?.getAttribute('data-docid') ||
                container?.getAttribute('data-id');
            const primaryPhoto = img.matches('img#irc_mi, img.sFlh5c, img.n3VNCb, img.r48jcc');
            if (!selectedIDs.has(id) && !(primaryPhoto && activePreview)) continue;
            if (context.existingImages.get(img) === url && !selectedIDs.has(id)) continue;
            appendLoadedPreview(urls, img, context);
        }
        return [...urls];
    }

    // Read only the image belonging to the active result. A remote image can
    // be visible in WebKit even if a second download of its URL would fail.
    window.fastPullFrame = (token, id, request) => {
        if (token !== activeToken || detailSelection?.id !== id) return null;
        const context = detailSelection.context;
        const photos = [...context.photos].sort((a, b) =>
            b.naturalWidth * b.naturalHeight - a.naturalWidth * a.naturalHeight);
        for (const img of photos) {
            const src = img.currentSrc || img.src;
            const w = img.naturalWidth, h = img.naturalHeight;
            if (!src || !img.isConnected || img.closest('[aria-hidden="true"]') || w * h > 32000000) continue;
            let {x, y, width, height} = img.getBoundingClientRect();
            if (width < 80 || height < 80) continue;
            const style = getComputedStyle(img);
            if (style.visibility !== 'visible' || Number(style.opacity) < 0.98) continue;
            if (style.objectFit === 'contain' && style.objectPosition === '50% 50%') {
                const scale = Math.min(width / w, height / h);
                x += (width - w * scale) / 2;
                y += (height - h * scale) / 2;
                width = w * scale;
                height = h * scale;
            }
            if (Math.abs(Math.log(width * h / (height * w))) > 0.03) continue;
            if (context.captureRequest !== request) {
                context.captureRequest = request;
                context.captured = new Map();
            }
            if (context.captured.size >= 5 || context.captured.get(src) >= width * height * 0.95) continue;
            const inline = /^data:image\/(jpeg|png|webp|gif);base64,/i.test(src) && src.length < 6000000;
            if (!inline) {
                if (x < 0 || y < 0 || x + width > innerWidth || y + height > innerHeight) continue;
                // Wait for overlapping menus, loading indicators and animations to clear.
                const points = [0.1, 0.5, 0.9];
                if (!points.every(u => points.every(v =>
                    document.elementFromPoint(x + u * width, y + v * height) === img))) continue;
            }
            context.captured.set(src, width * height);
            return inline ? { inline: src } : { x, y, width, height, naturalWidth: w };
        }
        return null;
    };

    window.fastPullDetail = (token, id, thumb, browsing = false) => {
        if (token !== activeToken) return [];
        if (detailSelection?.id !== id) {
            const match = resultTiles.get(id) || [...resultTiles.values()].find(entry => entry.result.thumbnail === thumb);
            if (!match) return [];
            const card = match.img.closest('[data-docid], [data-tbnid]');
            const control = match.img.closest('button, [role="button"]') || match.img;
            // A basic results page links straight to the publisher. Never
            // follow that link or click a nearby menu while browsing the grid.
            if (browsing && (!card || !match.img.isConnected || control.closest('a[href], form'))) return null;
            if (browsing && resultTiles.size < 6 && document.readyState !== 'complete') return [];
            detailSelection = { id, context: photoContext(match.img, match.result) };
            if (!selectedInPreview(detailSelection.context.ids)) control.click();
        }
        indexOriginals();
        return largerImages(detailSelection.context);
    };

    window.fastPullBegin = token => {
        if (token === activeToken) {
            update();
            return;
        }
        activeToken = token;
        detailSelection = undefined;
        latestPayload = undefined;
        observer ??= new MutationObserver(scheduleUpdate);
        observer.observe(document, {
            childList: true,
            subtree: true,
            attributes: true,
            attributeFilter: ['src', 'data-src', 'srcset', 'href', 'data-iurl', 'data-original', 'data-ou', 'data-tbnid']
        });
        document.addEventListener('load', scheduleUpdate, true);
        update();
    };

    window.fastPullEnd = token => {
        if (token !== activeToken) return;
        observer?.disconnect();
        document.removeEventListener('load', scheduleUpdate, true);
        clearTimeout(updateTimer);
        updateTimer = undefined;
        activeToken = undefined;
    };

    if (window.fastPullToken !== undefined) window.fastPullBegin(window.fastPullToken);
})();
