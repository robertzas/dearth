/// Web/unsupported fallback: no POSIX file modes to manage.
bool createPrivateFile(String path) => false;

bool setPosixMode(String path, int mode) => false;
