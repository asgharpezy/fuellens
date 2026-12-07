(() => {
    const accountKey = 'fuellens.session';
    let listener;
    let registration;
    let database;
    let endpoint;
    let publishableKey;
    let refreshInFlight;
    let reminderTimer;
    let chartLibrary;
    const charts = new WeakMap();

    const readSession = () => JSON.parse(localStorage.getItem(accountKey) || 'null');
    const writeSession = session => {
        if (session) localStorage.setItem(accountKey, JSON.stringify(session));
        else localStorage.removeItem(accountKey);
    };

    async function authRequest(path, body, token) {
        const response = await fetch(endpoint + '/auth/v1/' + path, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', apikey: publishableKey, ...(token ? { Authorization: 'Bearer ' + token } : {}) },
            body: JSON.stringify(body), cache: 'no-store'
        });
        if (!response.ok) {
            const data = await response.json().catch(() => ({}));
            const error = new Error(data.msg || data.message || data.error_description || 'Sign-in could not be completed.');
            error.status = response.status;
            error.code = data.error_code ?? data.code;
            throw error;
        }
        return response.status === 204 ? null : response.json();
    }

    function storeToken(data, session) {
        const userId = data.user?.id ?? session?.userId;
        if (!userId || !data.refresh_token || !data.access_token) throw new Error('The authentication response was incomplete.');
        const updated = { userId, access: data.access_token, refresh: data.refresh_token,
            expires: Date.now() + (data.expires_in ?? 3600) * 1000 };
        writeSession(updated);
        return updated;
    }

    function openDb() {
        return database ??= new Promise((resolve, reject) => {
            const request = indexedDB.open('FuelLens', 1);
            request.onupgradeneeded = () => request.result.createObjectStore('private');
            request.onerror = () => reject(request.error);
            request.onsuccess = () => resolve(request.result);
        });
    }

    async function storage(mode, action) {
        const db = await openDb();
        return new Promise((resolve, reject) => {
            const transaction = db.transaction('private', mode);
            const request = action(transaction.objectStore('private'));
            transaction.oncomplete = () => resolve(request.result ?? null);
            transaction.onerror = () => reject(transaction.error);
            transaction.onabort = () => reject(transaction.error ?? new Error('The active FuelLens account changed.'));
        });
    }

    function loadScript(url) {
        return new Promise((resolve, reject) => {
            const script = document.createElement('script');
            script.src = new URL(url, document.baseURI).href;
            script.onload = resolve;
            script.onerror = () => { script.remove(); reject(new Error('The required browser library could not be loaded.')); };
            document.head.append(script);
        });
    }

    if ('serviceWorker' in navigator) {
        navigator.serviceWorker.register(new URL('service-worker.js', document.baseURI)).then(worker => {
            registration = worker;
            const check = () => { if (worker.waiting && navigator.serviceWorker.controller) listener?.invokeMethodAsync('NewVersion'); };
            worker.addEventListener('updatefound', () => worker.installing?.addEventListener('statechange', check));
            check();
        }).catch(console.warn);
    }

    const fuel = window.fuel = {
        async bind(reference) {
            listener = reference;
            addEventListener('online', () => listener.invokeMethodAsync('ConnectionChanged', true));
            addEventListener('offline', () => listener.invokeMethodAsync('ConnectionChanged', false));
            addEventListener('storage', event => {
                if (event.key === accountKey)
                    listener.invokeMethodAsync('SessionChanged', readSession()?.userId ?? null);
            });
            if (registration?.waiting && navigator.serviceWorker.controller) listener.invokeMethodAsync('NewVersion');
            return navigator.onLine;
        },
        dialog(element) { if (element && !element.open) element.showModal(); },
        update() {
            if (!registration?.waiting) return;
            navigator.serviceWorker.addEventListener('controllerchange', () => location.reload(), { once: true });
            registration.waiting.postMessage('activate');
        },
        cache: {
            get: key => storage('readonly', store => store.get(key)),
            set: (key, value) => storage('readwrite', store => store.put(value, key)),
            clear: expected => storage('readwrite', store => {
                const request = store.get('active-user');
                request.onsuccess = () => {
                    if (!expected || request.result === expected) store.clear();
                };
                return request;
            }),
            claim: user => storage('readwrite', store => {
                const request = store.get('active-user');
                request.onsuccess = () => {
                    if (request.result !== user) {
                        store.clear();
                        store.put(user, 'active-user');
                    }
                };
                return request;
            }),
            queue: user => storage('readonly', store => store.getAll(IDBKeyRange.bound('queue:' + user + ':', 'queue:' + user + ':\uffff'))),
            queuePut: (user, operation, draft) => storage('readwrite', store => {
                const request = store.get('active-user');
                request.onsuccess = () => {
                    if (request.result === user) store.put(draft, 'queue:' + user + ':' + operation);
                    else store.transaction.abort();
                };
                return request;
            }),
            queueRemove: (user, operation) => storage('readwrite', store => store.delete('queue:' + user + ':' + operation))
        },
        demo(mode) {
            if (mode === 'enable') sessionStorage.setItem('fuellens.demo', '1');
            if (mode === 'disable') sessionStorage.removeItem('fuellens.demo');
            return sessionStorage.getItem('fuellens.demo') === '1';
        },
        auth: {
            init(url, key) {
                endpoint = url;
                publishableKey = key;
                return readSession()?.userId ?? null;
            },
            async authenticate(email, password, register) {
                const path = register ? 'signup' : 'token?grant_type=password';
                let result;
                try {
                    result = await authRequest(path, { email, password });
                } catch (error) {
                    if (error.status === 429)
                        throw new Error('Too many attempts. Wait a moment and try again.');
                    if (error.code === 'weak_password' || (register && error.code === 'validation_failed'))
                        throw new Error(error.message);
                    if (register && (error.code === 'user_already_exists' || error.code === 'email_exists'))
                        throw new Error('This username is already in use. Sign in or choose another username.');
                    if (register && (error.code === 'signup_disabled' || error.code === 'email_provider_disabled'))
                        throw new Error('Account registration is unavailable. Contact your FuelLens administrator.');
                    if (!register && (error.code === 'invalid_credentials' || error.code === 'invalid_grant'))
                        throw new Error('Check your username and password and try again.');
                    throw new Error('FuelLens could not connect to sign you in. Try again or contact your administrator.');
                }
                if (register && !result?.access_token)
                    throw new Error('The account service needs to be configured for username registration. Contact your FuelLens administrator.');
                return storeToken(result).userId;
            },
            async token(force) {
                const initial = readSession();
                if (!initial) return null;
                if (!force && Date.now() + 90000 < initial.expires) return initial.access;
                const refresh = async () => {
                    const session = readSession();
                    if (!session || session.userId !== initial.userId) return null;
                    if (session.access !== initial.access && Date.now() + 90000 < session.expires) return session.access;
                    try {
                        const data = await authRequest('token?grant_type=refresh_token', { refresh_token: session.refresh });
                        if (readSession()?.refresh !== session.refresh) return null;
                        return storeToken(data, session).access;
                    } catch (error) {
                        if (error.status === 400 || error.status === 401 || error.status === 403) {
                            if (readSession()?.refresh === session.refresh) writeSession(null);
                            return null;
                        }
                        throw error;
                    }
                };
                if (navigator.locks) return navigator.locks.request(accountKey, refresh);
                refreshInFlight ??= refresh().finally(() => { refreshInFlight = null; });
                return refreshInFlight;
            },
            async signOut() {
                const session = readSession();
                writeSession(null);
                fuel.reminder.configure(false);
                if (session && endpoint && navigator.onLine)
                    await Promise.race([authRequest('logout?scope=local', {}, session.access).catch(() => {}), new Promise(resolve => setTimeout(resolve, 1500))]);
            }
        },
        theme(theme) {
            document.documentElement.dataset.theme = theme;
            localStorage.setItem('fuellens-theme', theme);
        },
        download(name, content, type, bom) {
            const url = URL.createObjectURL(new Blob([bom ? '\uFEFF' : '', content], { type: type + ';charset=utf-8' }));
            const link = document.createElement('a');
            link.href = url;
            link.download = name;
            link.click();
            setTimeout(() => URL.revokeObjectURL(url), 1000);
        },
        reminder: {
            async permission() {
                if (!('Notification' in window)) return 'unsupported';
                return Notification.requestPermission();
            },
            configure(enabled, time, timezone) {
                clearInterval(reminderTimer);
                if (!enabled || !time || !('Notification' in window)) return;
                const formatter = new Intl.DateTimeFormat('en-CA', { timeZone: timezone, year: 'numeric', month: '2-digit',
                    day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
                const check = async () => {
                    if (Notification.permission !== 'granted') return;
                    const parts = Object.fromEntries(formatter.formatToParts(new Date()).map(part => [part.type, part.value]));
                    const day = [parts.year, parts.month, parts.day].join('-');
                    if (parts.hour + ':' + parts.minute !== time.slice(0, 5) || sessionStorage.getItem('fuellens.reminded') === day) return;
                    sessionStorage.setItem('fuellens.reminded', day);
                    try {
                        if (registration?.active) await registration.showNotification('FuelLens', { body: 'Time to log your odometer reading.' });
                        else new Notification('FuelLens', { body: 'Time to log your odometer reading.' });
                    } catch { /* This browser does not support notifications in the current context. */ }
                };
                reminderTimer = setInterval(check, 20000);
                check();
            }
        },
        async chart(canvas, points, metric) {
            chartLibrary ??= loadScript('js/vendor/chart.umd.min.js').catch(error => { chartLibrary = null; throw error; });
            await chartLibrary;
            if (!canvas?.isConnected) return;
            charts.get(canvas)?.destroy();
            const style = getComputedStyle(document.documentElement);
            const muted = style.getPropertyValue('--muted').trim();
            const border = style.getPropertyValue('--line').trim();
            const accent = style.getPropertyValue('--chart').trim();
            const value = { expense: 'expense', monthly: 'expense', distance: 'distance', consumption: 'consumption', mileage: 'mileage' }[metric];
            const bars = metric === 'monthly' || metric === 'distance';
            const gradient = canvas.getContext('2d').createLinearGradient(0, 0, 0, 230);
            gradient.addColorStop(0, 'rgba(104,163,105,.24)');
            gradient.addColorStop(1, 'rgba(104,163,105,0)');
            const format = new Intl.NumberFormat('en-IN', { maximumFractionDigits: 1,
                ...(value === 'expense' ? { style: 'currency', currency: 'INR', maximumFractionDigits: 0 } : {}) });
            const chart = new Chart(canvas, {
                type: bars ? 'bar' : 'line',
                data: { labels: points.map(point => point.label), datasets: [{ data: points.map(point => point[value]),
                    borderColor: accent, backgroundColor: bars ? accent : gradient,
                    borderWidth: 2, borderRadius: 5, pointRadius: points.length < 15 ? 3 : 0,
                    pointHoverRadius: 5, tension: .32, fill: !bars }] },
                options: { animation: false, responsive: true, maintainAspectRatio: false,
                    interaction: { mode: 'index', intersect: false },
                    plugins: { legend: { display: false }, tooltip: { callbacks: { label: item => format.format(item.parsed.y) } } },
                    scales: { x: { grid: { display: false }, ticks: { color: muted, maxTicksLimit: 7 }, border: { display: false } },
                        y: { beginAtZero: true, grid: { color: border }, ticks: { color: muted, maxTicksLimit: 5, callback: amount => format.format(amount) }, border: { display: false } } } }
            });
            charts.set(canvas, chart);
        },
        chartDispose(canvas) { if (canvas) charts.get(canvas)?.destroy(); },
        async initOcr() { return import(new URL('js/ocr.js', document.baseURI).href); },
        async photo(input, canvas) { return (await fuel.initOcr()).open(input, canvas); },
        async rotate(canvas) { return (await fuel.initOcr()).rotate(canvas); },
        async cropReset(canvas) { return (await fuel.initOcr()).reset(canvas); },
        async compress(canvas) { return (await fuel.initOcr()).compress(canvas); },
        async recognize(canvas, previous, next) { return (await fuel.initOcr()).recognize(canvas, previous, next); }
    };
})();
