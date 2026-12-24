// Command lib builds piacore as a C shared library (piacore.dll /
// libpiacore.so) consumed by the Flutter app through dart:ffi.
//
// Every function returning *C.char hands ownership to the caller, who must
// release it with PiaFree.
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"unsafe"

	"piacore/syncsvc"
	"piacore/vpn"
)

//export PiaRegions
func PiaRegions() *C.char { return C.CString(vpn.RegionsJSON()) }

//export PiaConnect
func PiaConnect(cfg *C.char) *C.char { return C.CString(vpn.ConnectJSON(C.GoString(cfg))) }

//export PiaStatus
func PiaStatus() *C.char { return C.CString(vpn.StatusJSON()) }

//export PiaDisconnect
func PiaDisconnect() { vpn.Disconnect() }

// PiaLoadEpg downloads and parses XMLTV guides through the tunnel. Blocking.
//
//export PiaLoadEpg
func PiaLoadEpg(req *C.char) *C.char {
	out := vpn.EpgJSON(C.GoString(req))
	syncsvc.PublishEPGIfRunning(out) // PC: share the finished guide with phones/TVs
	return C.CString(out)
}

// SyncPullEpg fetches the finished guide from the paired PC. Blocking.
//
//export SyncPullEpg
func SyncPullEpg(req *C.char) *C.char { return C.CString(syncsvc.EPGPullJSON(C.GoString(req))) }

// SyncPublishGenres offers the movie genres to paired devices (PC side).
//
//export SyncPublishGenres
func SyncPublishGenres(genres *C.char) *C.char {
	return C.CString(syncsvc.GenresPublishJSON(C.GoString(genres)))
}

// SyncPullGenres fetches them from the paired PC. Blocking.
//
//export SyncPullGenres
func SyncPullGenres(req *C.char) *C.char {
	return C.CString(syncsvc.GenresPullJSON(C.GoString(req)))
}

// SyncPublishWatched offers what was watched, and the favorite movies and
// shows, to paired devices (PC side).
//
//export SyncPublishWatched
func SyncPublishWatched(doc *C.char) *C.char {
	return C.CString(syncsvc.WatchedPublishJSON(C.GoString(doc)))
}

// SyncPullWatched fetches that from the paired PC. Blocking.
//
//export SyncPullWatched
func SyncPullWatched(req *C.char) *C.char {
	return C.CString(syncsvc.WatchedPullJSON(C.GoString(req)))
}

// PiaGuideChannels lists the channels offered by one guide URL. Blocking.
//
//export PiaGuideChannels
func PiaGuideChannels(url *C.char) *C.char { return C.CString(vpn.GuideChannelsJSON(C.GoString(url))) }

// PiaVodCatalog loads the movie or series list through the tunnel. Blocking.
//
//export PiaVodCatalog
func PiaVodCatalog(req *C.char) *C.char { return C.CString(vpn.VodCatalogJSON(C.GoString(req))) }

// ---- PC <-> Android settings sync (see syncsvc) ----

//export SyncServerStart
func SyncServerStart(state *C.char) *C.char {
	return C.CString(syncsvc.ServerStartJSON(C.GoString(state)))
}

//export SyncServerPublish
func SyncServerPublish(payload *C.char) *C.char {
	return C.CString(syncsvc.ServerPublishJSON(C.GoString(payload)))
}

//export SyncServerStatus
func SyncServerStatus() *C.char { return C.CString(syncsvc.ServerStatusJSON()) }

//export SyncServerDecide
func SyncServerDecide(req *C.char) *C.char {
	return C.CString(syncsvc.ServerDecideJSON(C.GoString(req)))
}

// SyncDiscover broadcasts for a PC on the LAN. Blocking (~1.5 s).
//
//export SyncDiscover
func SyncDiscover(req *C.char) *C.char { return C.CString(syncsvc.DiscoverJSON(C.GoString(req))) }

// SyncPull asks the PC for settings (long-poll, up to ~25 s). Blocking.
//
//export SyncPull
func SyncPull(req *C.char) *C.char { return C.CString(syncsvc.PullJSON(C.GoString(req))) }

//export PiaFree
func PiaFree(p *C.char) { C.free(unsafe.Pointer(p)) }

func main() {}
