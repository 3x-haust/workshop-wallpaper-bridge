using System.Text.RegularExpressions;
using DepotDownloader;

namespace WorkshopBridge;

// The shared materials and shaders scenes refer to, from the copy of Wallpaper Engine the account owns.
// Steam decides about access exactly as it does for a full installation.
// Left out: the models of the wallpaper editor, most of the folder's size, which no wallpaper reads.
internal static class SceneAssets
{
    private const uint AppID = 431960, DepotID = 431961;
    internal static readonly Regex Files = new("^assets/(?!datasets(/|$)).", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

    public static async Task DownloadAsync()
    {
        var config = ContentDownloader.Config;
        config.FilesToDownload = [];
        config.FilesToDownloadRegex = [Files];
        config.UsingFileList = true;
        try
        {
            await ContentDownloader.DownloadAppAsync(AppID, [(DepotID, ContentDownloader.INVALID_MANIFEST_ID)],
                ContentDownloader.DEFAULT_BRANCH, "windows", null, null, false, false);
        }
        finally { config.UsingFileList = false; }
    }
}
