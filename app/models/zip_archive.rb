require "zlib"

# A minimal ZIP writer for the plan export: stored (uncompressed) entries,
# UTF-8 file names (general-purpose flag bit 11), no directories, no zip64.
# Hand-written because rubyzip is a test-only dependency here. [engineering]
class ZipArchive
  Entry = Struct.new(:name, :data, :crc, :offset, :dos_time, :dos_date)

  def initialize(time = Time.current)
    @time = time
    @entries = []
  end

  def add(name, data)
    @entries << Entry.new(name.b, data.b, Zlib.crc32(data.b), nil, dos_time, dos_date)
    self
  end

  def to_s
    out = "".b
    @entries.each do |e|
      e.offset = out.bytesize
      out << [ 0x04034b50, 20, 0x0800, 0, e.dos_time, e.dos_date, e.crc, e.data.bytesize, e.data.bytesize, e.name.bytesize, 0 ].pack("VvvvvvVVVvv")
      out << e.name << e.data
    end
    central_start = out.bytesize
    @entries.each do |e|
      out << [ 0x02014b50, 20, 20, 0x0800, 0, e.dos_time, e.dos_date, e.crc, e.data.bytesize, e.data.bytesize, e.name.bytesize, 0, 0, 0, 0, 0, e.offset ].pack("VvvvvvvVVVvvvvvVV")
      out << e.name
    end
    central_size = out.bytesize - central_start
    out << [ 0x06054b50, 0, 0, @entries.size, @entries.size, central_size, central_start, 0 ].pack("VvvvvVVv")
    out
  end

  private
    def dos_time = (@time.hour << 11) | (@time.min << 5) | (@time.sec / 2)
    def dos_date = ((@time.year - 1980) << 9) | (@time.month << 5) | @time.day
end
