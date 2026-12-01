# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'rbconfig'
require 'tmpdir'

module RubyLLM
  class CodeExecution
    # The application's Ruby, as code execution mounts it: the installation
    # read-only, with every gem in its gem directory hidden except Ruby's
    # default and bundled gems, including installations with separate
    # directories for system and installed gems. Other gem directories,
    # Bundler's git checkouts, and RubyGems' cache and documents are hidden.
    # RubyGems lists the plugins directory on every +gem+ command, so only
    # the application's plugin files are hidden. macOS refuses to list a
    # hidden directory.
    class RubyInstallation # :nodoc:
      HIDDEN_DIRECTORIES = %w[bundler cache doc].freeze
      BUILD_MARKER = 'gem.build_complete'

      # Ruby's bundled gems that Gem::BUNDLED_GEMS::SINCE may leave out, by
      # the Ruby version that first bundled them. SINCE lists only the gems
      # that recently stopped being default gems, and an installed Ruby
      # keeps no other list of them.
      BUNDLED_GEMS = {
        '3.2' => %w[minitest power_assert rake test-unit rexml rss net-ftp net-imap net-pop net-smtp matrix prime rbs
                    typeprof debug],
        '3.4' => %w[repl_type_completor],
        '4.0' => %w[readline]
      }.freeze

      def self.current
        @current ||= new
      end

      def initialize(prefix: RbConfig::CONFIG['prefix'], gem_dir: Gem.default_dir, gem_path: Gem.path,
                     default_specifications_dir: Gem.default_specifications_dir)
        @prefix = prefix
        @gem_path = gem_path
        @default_specifications_dir = default_specifications_dir
        @system_gem_dir = File.dirname(default_specifications_dir, 2)
        @gem_dirs = [gem_dir, @system_gem_dir].uniq
      end

      def readable
        [@prefix, *@gem_dirs.reject { |dir| dir.start_with?(File.join(@prefix, '')) }]
      end

      # Returns Ruby, its shared library, and its extensions: the files
      # whose own libraries, such as Homebrew's libyaml and OpenSSL on
      # macOS, a sandbox lets Ruby load.
      def libraries
        @libraries ||= [RbConfig.ruby, *shared_library,
                        *Dir.glob(File.join(RbConfig::CONFIG['archdir'], '**', "*.#{RbConfig::CONFIG['DLEXT']}"))]
                       .select { |path| File.file?(path) }.freeze
      end

      def denied
        @denied ||= [
          *application_gems.flat_map { |stub| gem_paths(stub) },
          *@gem_dirs.product(HIDDEN_DIRECTORIES).map { |dir, name| File.join(dir, name) },
          *(@gem_path - @gem_dirs)
        ].select { |path| File.exist?(path) }.uniq.freeze
      end

      # Returns a directory, built once under +cache_dir+, or under a
      # private temporary directory without one, that holds only Ruby's
      # bundled gems: their gemspecs, and links to their files. A GEM_PATH
      # with it instead of the gem directory finds no hidden application
      # gem, so <tt>gem install</tt> installs every dependency and RubyGems
      # never activates a gem whose files the sandbox hides. Default gems
      # load from any GEM_PATH.
      def ruby_gems(cache_dir)
        cache_dir ||= (@private_dir ||= Dir.mktmpdir('ruby_llm-ruby-gems-'))
        directory = File.join(cache_dir, "bundled-gems-#{ruby_gems_key}")
        return directory if File.exist?("#{directory}.ready")

        FileUtils.mkdir_p(cache_dir)
        File.open("#{directory}.lock", File::RDWR | File::CREAT, 0o644) do |lock|
          lock.flock(File::LOCK_EX)
          link_ruby_gems(directory) unless File.exist?("#{directory}.ready")
        end
        directory
      end

      def ruby_gem?(name)
        default_gems.include?(name) || bundled_gems.include?(name)
      end

      private

      def shared_library
        return unless RbConfig::CONFIG['ENABLE_SHARED'] == 'yes'

        File.join(RbConfig::CONFIG['libdir'], RbConfig::CONFIG['LIBRUBY_SO'])
      end

      def application_gems
        installed_stubs.reject { |stub| ruby_gem?(stub.name) }
      end

      def installed_stubs
        @gem_dirs.flat_map do |dir|
          Dir.glob(File.join(dir, 'specifications', '*.gemspec')).map do |path|
            Gem::StubSpecification.gemspec_stub(path, dir, File.join(dir, 'gems'))
          end
        end
      end

      def bundled_gem_stubs
        installed_stubs.select { |stub| bundled_gems.include?(stub.name) && !default_gems.include?(stub.name) }
                       .uniq(&:full_name)
      end

      def ruby_gems_key
        Digest::SHA256.hexdigest([RbConfig.ruby, RUBY_VERSION, *bundled_gem_stubs.map(&:full_name)].join("\n"))[0, 24]
      end

      def link_ruby_gems(directory)
        FileUtils.rm_rf(directory)
        FileUtils.mkdir_p(File.join(directory, 'specifications'))
        bundled_gem_stubs.each do |stub|
          [stub.full_gem_path, extensions_dir(stub)].each do |path|
            next unless File.exist?(path)

            link = File.join(directory, path.delete_prefix(File.join(stub.base_dir, '')))
            FileUtils.mkdir_p(File.dirname(link))
            File.symlink(path, link)
          end
          FileUtils.cp(stub.loaded_from, File.join(directory, 'specifications'))
        end
        File.write("#{directory}.ready", '')
      end

      def extensions_dir(stub)
        File.join(stub.base_dir, 'extensions', Gem::Platform.local.to_s, Gem.extension_api_version, stub.full_name)
      end

      def gem_paths(stub)
        extensions = extensions_dir(stub)
        built = Dir.exist?(extensions) ? Dir.children(extensions) - [BUILD_MARKER] : []
        [stub.full_gem_path, *built.map { |name| File.join(extensions, name) },
         File.join(stub.base_dir, 'plugins', "#{stub.name}_plugin.rb")]
      end

      def default_gems
        @default_gems ||= Dir.glob(File.join(@default_specifications_dir, '*.gemspec')).map do |path|
          Gem::StubSpecification.default_gemspec_stub(path, @system_gem_dir, File.join(@system_gem_dir, 'gems')).name
        end
      end

      def bundled_gems
        @bundled_gems ||= bundled_gems_file || (bundled_gems_table | bundled_gems_constant)
      end

      def bundled_gems_table
        ruby = Gem::Version.new(RUBY_VERSION)
        BUNDLED_GEMS.select { |version, _| ruby >= Gem::Version.new(version) }.values.flatten
      end

      def bundled_gems_file
        path = File.join(RbConfig::CONFIG['srcdir'].to_s, 'gems', 'bundled_gems')
        return unless File.file?(path)

        File.readlines(path).filter_map { |line| line.split.first unless line.start_with?('#') || line.strip.empty? }
      end

      def bundled_gems_constant
        require 'bundled_gems' unless defined?(Gem::BUNDLED_GEMS)
        Gem::BUNDLED_GEMS::SINCE.keys
      rescue LoadError, NameError
        []
      end
    end
  end
end
