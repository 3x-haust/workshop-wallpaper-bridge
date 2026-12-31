// Says once a second, on one line, what this Mac is playing in any app. Only reads; ends with the app that started it.
ObjC.import('Foundation');
ObjC.bindFunction('getppid', ['int', []]);
ObjC.bindFunction('dispatch_get_global_queue', ['id', ['long', 'unsigned long']]);

function run() {
    const output = $.NSFileHandle.fileHandleWithStandardOutput;
    const say = (value) => output.writeData($(JSON.stringify(value) + '\n').dataUsingEncoding(4));
    const wait = (seconds) => $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(seconds));
    const isThere = (value) => value && !value.isNil();
    const text = (from, name) => from.respondsToSelector(name) ? String(ObjC.unwrap(from[name]) || '').slice(0, 4096) : '';
    const number = (from, name) => { const value = from.respondsToSelector(name) ? Number(from[name]) : 0; return isFinite(value) ? value : 0; };

    const framework = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/');
    const center = isThere(framework) && framework.load ? $.NSClassFromString('MRNowPlayingRequest') : null;
    if (!center || !['localNowPlayingItem', 'localIsPlaying', 'localNowPlayingPlayerPath'].every((name) => center.respondsToSelector(name))) return say({ unavailable: true });

    function picture() {
        const ask = 'requestNowPlayingItemArtworkOnQueue:completion:';
        if (!center.instancesRespondToSelector(ask)) return null;
        let found = null, isDone = false;
        center.alloc.initWithPlayerPath(center.localNowPlayingPlayerPath).performSelectorWithObjectWithObject(ask, $.dispatch_get_global_queue(0, 0), ObjC.block(['void', ['id', 'id']], (artwork) => {
            const data = isThere(artwork) ? artwork.imageData : null;
            if (isThere(data) && data.length <= 8388608) found = ObjC.unwrap(data.base64EncodedStringWithOptions(0));
            isDone = true;
        }));
        for (let turn = 0; turn < 10 && !isDone; turn += 1) wait(0.05);
        return found;
    }

    const parent = $.getppid();
    let shown = null, wanted = null, tries = 0, quiet = 0;
    while ($.getppid() === parent) {
        const item = center.localNowPlayingItem, facts = isThere(item) ? item.metadata : null;
        if (isThere(facts)) {
            quiet = 0;
            const now = {
                state: center.localIsPlaying ? 1 : 2, title: text(facts, 'title'), artist: text(facts, 'trackArtistName'), album: text(facts, 'albumName'),
                albumArtist: text(facts, 'albumArtistName'), duration: number(facts, 'duration'), position: number(facts, 'calculatedPlaybackPosition')
            };
            now.key = [now.title, now.artist, now.album, text(facts, 'artworkIdentifier')].join('\n');
            if (now.key !== wanted) { wanted = now.key; tries = 0; }
            // A picture often comes a little later than the name.
            if (shown !== wanted && tries < 5) {
                tries += 1;
                try { now.artwork = picture(); } catch (error) { now.artwork = null; }
                if (now.artwork) shown = wanted;
            }
            say(now);
        } else {
            // Between two songs there is nothing for a moment.
            quiet += 1;
            if (quiet > 1) say({ state: 0 });
        }
        wait(1);
    }
}
