pkgs: {
  website = {
    repo = "https://github.com/Tsunami014/Website";
    packages = [ pkgs.minify pkgs.python3 ];
    build = "./build.sh";
    run = "python3 -m http.server 2203 --bind 127.0.0.1 -d out/";
  };
}
