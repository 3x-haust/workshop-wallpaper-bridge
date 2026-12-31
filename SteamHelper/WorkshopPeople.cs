using System.Text.Json;
using SteamKit2;
using SteamKit2.Internal;
using EPublishedFileQueryType = SteamKit2.EPublishedFileQueryType;

namespace WorkshopBridge;

/// Lists that belong to someone, and who made an item.
internal static class WorkshopPeople
{
    internal static readonly Dictionary<string, string> Lists = new(StringComparer.Ordinal)
    {
        ["favorites"] = "myfavorites", ["likes"] = "filesvotedup", ["own"] = "myfiles",
    };
    internal static readonly Dictionary<string, EPublishedFileQueryType> Sorts = new(StringComparer.Ordinal)
    {
        ["followed"] = EPublishedFileQueryType.CreatedByFollowedUsersRankedByPublicationDate,
        ["friendFavorites"] = EPublishedFileQueryType.FavoritedByFriendsRankedByPublicationDate,
        ["friendItems"] = EPublishedFileQueryType.CreatedByFriendsRankedByPublicationDate,
    };

    private static T Service<T>(SteamClient client) where T : SteamUnifiedMessages.UnifiedService, new() =>
        client.GetHandler<SteamUnifiedMessages>().CreateService<T>();

    internal static CPublishedFile_GetUserFiles_Request BuildListRequest(string list, int page, ulong steamID, CPublishedFile_QueryFiles_Request search)
    {
        var request = new CPublishedFile_GetUserFiles_Request
        {
            appid = 431960, steamid = steamID, type = Lists[list], page = (uint)page, numperpage = DepotDownloader.Steam3Session.SearchPageSize,
            return_tags = true, return_previews = true, return_short_description = true, filetype = uint.MaxValue,
        };
        request.excludedtags.AddRange(search.excludedtags);
        return request;
    }

    internal static async Task<CPublishedFile_QueryFiles_Response> List(SteamClient client, CPublishedFile_GetUserFiles_Request request)
    {
        var response = await Service<PublishedFile>(client).GetUserFiles(request);
        if (response.Result != EResult.OK) throw new HelperFailure("unavailable");
        var result = new CPublishedFile_QueryFiles_Response { total = response.Body.total };
        result.publishedfiledetails.AddRange(response.Body.publishedfiledetails);
        return result;
    }

    /// The author and the score; an item still shows without them.
    internal static async Task<WorkshopItem> About(SteamClient client, WorkshopItem item)
    {
        try
        {
            var votes = new CPublishedFile_GetDetails_Request { appid = 431960, includevotes = true };
            votes.publishedfileids.Add(ulong.Parse(item.id));
            var scored = await Service<PublishedFile>(client).GetDetails(votes);
            var score = scored.Result == EResult.OK ? scored.Body.publishedfiledetails.FirstOrDefault()?.vote_data?.score : null;
            item = item with { score = score };
            if (item.creatorID == null) return item;
            var creator = ulong.Parse(item.creatorID);
            var people = new CPlayer_GetPlayerLinkDetails_Request();
            people.steamids.Add(creator);
            var person = await Service<Player>(client).GetPlayerLinkDetails(people);
            var known = person.Result == EResult.OK ? person.Body.accounts.FirstOrDefault()?.public_data : null;
            var works = await Service<PublishedFile>(client).GetUserFiles(new CPublishedFile_GetUserFiles_Request
            {
                appid = 431960, steamid = creator, type = "myfiles", page = 1, numperpage = 1, totalonly = true, filetype = uint.MaxValue,
            });
            return item with
            {
                creatorName = known?.persona_name,
                creatorAvatar = known?.sha_digest_avatar is { Length: 20 } hash ? $"https://avatars.steamstatic.com/{Convert.ToHexStringLower(hash)}_medium.jpg" : null,
                creatorItems = works.Result == EResult.OK ? works.Body.total : null,
            };
        }
        catch { return item; }
    }
}
