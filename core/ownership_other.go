//go:build !(darwin || linux) || android || ohos

package core

func initOwnership(homeDir string) {}

func scheduleReclaimOwnership() {}

func reclaimDirOwnership(path string) {}
