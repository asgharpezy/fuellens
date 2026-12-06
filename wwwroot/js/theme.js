try {
    document.documentElement.dataset.theme = localStorage.getItem('fuellens-theme') || 'system';
} catch {
    document.documentElement.dataset.theme = 'system';
}
